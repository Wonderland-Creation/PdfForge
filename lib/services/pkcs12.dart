/// Lettura dei certificati di firma in formato PKCS#12 (.p12 / .pfx).
///
/// Estrae la chiave privata (PKCS#8 DER) e i certificati X.509 (DER), che poi
/// vengono passati a `PdfDigitalSignatureIdentity.fromFiles`.
///
/// Supporta i formati che si trovano davvero in giro:
/// - moderno (OpenSSL 3, Windows 10+): PBES2 + PBKDF2 + AES-CBC, MAC SHA-256
/// - legacy (OpenSSL 1.x, vecchi export Windows, molti fornitori italiani):
///   pbeWithSHAAnd3-KeyTripleDES-CBC per la chiave, RC2-40 per i certificati
/// - codifica BER a lunghezza indefinita (export di Windows).
///
/// Puro Dart: gira in un isolate con `compute`.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:pointycastle/export.dart';

enum Pkcs12Error { notPkcs12, wrongPassword, unsupportedAlgorithm, noKey, noCertificate }

class Pkcs12Exception extends FormatException {
  const Pkcs12Exception(this.code, String message) : super(message);
  final Pkcs12Error code;
}

class Pkcs12Contents {
  const Pkcs12Contents(this.privateKeys, this.certificates);

  /// Chiavi private in formato PKCS#8 PrivateKeyInfo (DER).
  final List<Uint8List> privateKeys;

  /// Certificati X.509 (DER), nell'ordine del file.
  final List<Uint8List> certificates;
}

/// Argomenti per `compute`: (byte del file, password).
Pkcs12Contents parsePkcs12Args((Uint8List, String) a) => parsePkcs12(a.$1, a.$2);

Pkcs12Contents parsePkcs12(Uint8List bytes, String password) {
  try {
    return _parse(bytes, password);
  } on Pkcs12Exception {
    rethrow;
  } catch (_) {
    // Struttura inattesa (indici fuori range, tipi sbagliati...).
    throw const Pkcs12Exception(Pkcs12Error.notPkcs12, 'Il file non è un certificato .p12/.pfx valido');
  }
}

Pkcs12Contents _parse(Uint8List bytes, String password) {
  final _Node pfx;
  try {
    pfx = _Node.parse(bytes);
  } catch (_) {
    throw const Pkcs12Exception(Pkcs12Error.notPkcs12, 'Il file non è un certificato .p12/.pfx valido');
  }
  if (pfx.tag != 0x30 || pfx.children.length < 2) {
    throw const Pkcs12Exception(Pkcs12Error.notPkcs12, 'Il file non è un certificato .p12/.pfx valido');
  }

  final authSafe = pfx.children[1];
  if (authSafe.children.isEmpty || authSafe.children[0].oid != _oidData) {
    throw const Pkcs12Exception(
        Pkcs12Error.unsupportedAlgorithm, 'Certificato protetto con chiave pubblica: non supportato');
  }
  final authSafeData = authSafe.children[1].children.first.octets;

  // Le possibili codifiche della password: con PKCS#12 classico è
  // UTF-16BE con terminatore; per una password vuota alcuni programmi non
  // mettono nemmeno il terminatore.
  final candidates = <Uint8List>[_bmpPassword(password)];
  if (password.isEmpty) candidates.add(Uint8List(0));

  var bmp = candidates.first;
  if (pfx.children.length > 2) {
    final macData = pfx.children[2];
    final verified = candidates.where((p) => _verifyMac(macData, authSafeData, p)).toList();
    if (verified.isEmpty && _macCheckable(macData)) {
      throw const Pkcs12Exception(Pkcs12Error.wrongPassword, 'Password del certificato errata');
    }
    if (verified.isNotEmpty) bmp = verified.first;
  }

  final keys = <Uint8List>[];
  final certs = <Uint8List>[];
  final ctx = _PasswordContext(password, bmp);

  final contentInfos = _Node.parse(authSafeData);
  for (final ci in contentInfos.children) {
    final type = ci.children[0].oid;
    if (type == _oidData) {
      _readSafeContents(_Node.parse(ci.children[1].children.first.octets), ctx, keys, certs);
    } else if (type == _oidEncryptedData) {
      // EncryptedData ::= SEQ { version, EncryptedContentInfo }
      final encryptedData = ci.children[1].children.first;
      final eci = encryptedData.children[1];
      final alg = eci.children[1];
      if (eci.children.length < 3) continue;
      final plain = _decrypt(alg, eci.children[2].octets, ctx);
      _readSafeContents(_Node.parse(plain), ctx, keys, certs);
    }
    // envelopedData (cifratura a chiave pubblica): non usato per i file utente.
  }

  if (keys.isEmpty) {
    throw const Pkcs12Exception(Pkcs12Error.noKey, 'Il file non contiene una chiave privata');
  }
  if (certs.isEmpty) {
    throw const Pkcs12Exception(Pkcs12Error.noCertificate, 'Il file non contiene certificati');
  }
  return Pkcs12Contents(keys, certs);
}

// ------------------------------------------------------------------ bag

const _oidData = '1.2.840.113549.1.7.1';
const _oidEncryptedData = '1.2.840.113549.1.7.6';
const _oidKeyBag = '1.2.840.113549.1.12.10.1.1';
const _oidShroudedKeyBag = '1.2.840.113549.1.12.10.1.2';
const _oidCertBag = '1.2.840.113549.1.12.10.1.3';
const _oidSafeContentsBag = '1.2.840.113549.1.12.10.1.6';
const _oidX509Cert = '1.2.840.113549.1.9.22.1';

class _PasswordContext {
  _PasswordContext(this.text, this.bmp);
  final String text;
  final Uint8List bmp;
}

void _readSafeContents(_Node safeContents, _PasswordContext ctx, List<Uint8List> keys, List<Uint8List> certs) {
  for (final bag in safeContents.children) {
    if (bag.children.length < 2) continue;
    final id = bag.children[0].oid;
    final value = bag.children[1].children.first; // [0] EXPLICIT
    switch (id) {
      case _oidKeyBag:
        keys.add(value.encoded);
      case _oidShroudedKeyBag:
        // EncryptedPrivateKeyInfo ::= SEQ { AlgorithmIdentifier, OCTET STRING }
        keys.add(_decrypt(value.children[0], value.children[1].octets, ctx));
      case _oidCertBag:
        if (value.children[0].oid == _oidX509Cert) {
          certs.add(value.children[1].children.first.octets);
        }
      case _oidSafeContentsBag:
        _readSafeContents(value, ctx, keys, certs);
    }
  }
}

// ------------------------------------------------------------------ cifratura

const _pkcs12Pbe = '1.2.840.113549.1.12.1.';
const _oidPbes2 = '1.2.840.113549.1.5.13';
const _oidPbkdf2 = '1.2.840.113549.1.5.12';

Uint8List _decrypt(_Node algorithm, Uint8List data, _PasswordContext ctx) {
  final oid = algorithm.children[0].oid;
  final params = algorithm.children.length > 1 ? algorithm.children[1] : null;
  try {
    if (oid.startsWith(_pkcs12Pbe) && params != null) {
      return _decryptPkcs12Pbe(oid.substring(_pkcs12Pbe.length), params, data, ctx.bmp);
    }
    if (oid == _oidPbes2 && params != null) {
      return _decryptPbes2(params, data, ctx.text);
    }
  } on Pkcs12Exception {
    rethrow;
  } catch (_) {
    throw const Pkcs12Exception(Pkcs12Error.wrongPassword, 'Password del certificato errata');
  }
  throw Pkcs12Exception(Pkcs12Error.unsupportedAlgorithm, 'Cifratura del certificato non supportata ($oid)');
}

Uint8List _decryptPkcs12Pbe(String variant, _Node params, Uint8List data, Uint8List bmp) {
  final salt = params.children[0].octets;
  final iterations = params.children[1].integer;
  final (BlockCipher engine, int keyLen, int rc2Bits) = switch (variant) {
    '3' => (DESedeEngine(), 24, 0),
    '4' => (DESedeEngine(), 16, 0),
    '5' => (RC2Engine(), 16, 128),
    '6' => (RC2Engine(), 5, 40),
    _ => throw Pkcs12Exception(
        Pkcs12Error.unsupportedAlgorithm, 'Cifratura del certificato non supportata (PBE $variant)'),
  };
  var key = _pkcs12Kdf(c.sha1, 64, bmp, salt, iterations, 1, keyLen);
  final iv = _pkcs12Kdf(c.sha1, 64, bmp, salt, iterations, 2, 8);
  if (variant == '4') key = Uint8List.fromList([...key, ...key.sublist(0, 8)]); // 2-key → K1 K2 K1
  final CipherParameters keyParam =
      engine is RC2Engine ? RC2Parameters(key, bits: rc2Bits) : DESedeParameters(key);
  return _cbcDecrypt(engine, keyParam, iv, data);
}

Uint8List _decryptPbes2(_Node params, Uint8List data, String password) {
  final kdf = params.children[0];
  final scheme = params.children[1];
  if (kdf.children[0].oid != _oidPbkdf2) {
    throw const Pkcs12Exception(Pkcs12Error.unsupportedAlgorithm, 'Derivazione chiave non supportata');
  }
  final kp = kdf.children[1];
  final salt = kp.children[0].octets;
  final iterations = kp.children[1].integer;
  int? keyLength;
  var prf = c.sha1;
  for (final extra in kp.children.skip(2)) {
    if (extra.tag == 0x02) keyLength = extra.integer;
    if (extra.tag == 0x30) {
      prf = switch (extra.children[0].oid) {
        '1.2.840.113549.2.7' => c.sha1,
        '1.2.840.113549.2.8' => c.sha224,
        '1.2.840.113549.2.9' => c.sha256,
        '1.2.840.113549.2.10' => c.sha384,
        '1.2.840.113549.2.11' => c.sha512,
        final o => throw Pkcs12Exception(Pkcs12Error.unsupportedAlgorithm, 'PRF non supportata ($o)'),
      };
    }
  }

  final schemeOid = scheme.children[0].oid;
  final iv = scheme.children[1].octets;
  final (BlockCipher engine, int defaultLen) = switch (schemeOid) {
    '2.16.840.1.101.3.4.1.2' => (AESEngine(), 16),
    '2.16.840.1.101.3.4.1.22' => (AESEngine(), 24),
    '2.16.840.1.101.3.4.1.42' => (AESEngine(), 32),
    '1.2.840.113549.3.7' => (DESedeEngine(), 24),
    _ => throw Pkcs12Exception(Pkcs12Error.unsupportedAlgorithm, 'Cifratura non supportata ($schemeOid)'),
  };
  final key = _pbkdf2(prf, Uint8List.fromList(utf8.encode(password)), salt, iterations, keyLength ?? defaultLen);
  final CipherParameters keyParam = engine is DESedeEngine ? DESedeParameters(key) : KeyParameter(key);
  return _cbcDecrypt(engine, keyParam, iv, data);
}

Uint8List _cbcDecrypt(BlockCipher engine, CipherParameters key, Uint8List iv, Uint8List data) {
  final cbc = CBCBlockCipher(engine)..init(false, ParametersWithIV(key, iv));
  final bs = cbc.blockSize;
  if (data.isEmpty || data.length % bs != 0) {
    throw const FormatException('lunghezza dati cifrati non valida');
  }
  final out = Uint8List(data.length);
  for (var off = 0; off < data.length; off += bs) {
    cbc.processBlock(data, off, out, off);
  }
  // Padding PKCS#7: un byte sbagliato = password sbagliata.
  final pad = out.last;
  if (pad < 1 || pad > bs) throw const FormatException('padding');
  for (var i = out.length - pad; i < out.length; i++) {
    if (out[i] != pad) throw const FormatException('padding');
  }
  return Uint8List.sublistView(out, 0, out.length - pad);
}

// ------------------------------------------------------------------ MAC

final _macHashes = <String, (c.Hash, int)>{
  '1.3.14.3.2.26': (c.sha1, 64),
  '2.16.840.1.101.3.4.2.4': (c.sha224, 64),
  '2.16.840.1.101.3.4.2.1': (c.sha256, 64),
  '2.16.840.1.101.3.4.2.2': (c.sha384, 128),
  '2.16.840.1.101.3.4.2.3': (c.sha512, 128),
};

bool _macCheckable(_Node macData) {
  try {
    return _macHashes.containsKey(macData.children[0].children[0].children[0].oid);
  } catch (_) {
    return false;
  }
}

bool _verifyMac(_Node macData, Uint8List content, Uint8List bmp) {
  try {
    final digestInfo = macData.children[0];
    final alg = _macHashes[digestInfo.children[0].children[0].oid];
    if (alg == null) return false;
    final (hash, v) = alg;
    final expected = digestInfo.children[1].octets;
    final salt = macData.children[1].octets;
    final iterations = macData.children.length > 2 ? macData.children[2].integer : 1;
    final key = _pkcs12Kdf(hash, v, bmp, salt, iterations, 3, expected.length);
    final actual = c.Hmac(hash, key).convert(content).bytes;
    if (actual.length != expected.length) return false;
    var diff = 0;
    for (var i = 0; i < actual.length; i++) {
      diff |= actual[i] ^ expected[i];
    }
    return diff == 0;
  } catch (_) {
    return false;
  }
}

// ------------------------------------------------------------------ KDF

/// Password per il KDF PKCS#12: UTF-16BE con terminatore nullo (RFC 7292 B.1).
Uint8List _bmpPassword(String password) {
  final units = password.codeUnits;
  final out = Uint8List(units.length * 2 + 2);
  for (var i = 0; i < units.length; i++) {
    out[i * 2] = units[i] >> 8;
    out[i * 2 + 1] = units[i] & 0xff;
  }
  return out;
}

/// RFC 7292 appendice B.2. [v] = dimensione del blocco dell'hash in byte.
Uint8List _pkcs12Kdf(c.Hash hash, int v, Uint8List password, Uint8List salt, int iterations, int id, int n) {
  Uint8List fill(Uint8List src) {
    if (src.isEmpty) return Uint8List(0);
    final len = v * ((src.length + v - 1) ~/ v);
    return Uint8List.fromList(List.generate(len, (i) => src[i % src.length]));
  }

  final d = Uint8List(v)..fillRange(0, v, id);
  final i = Uint8List.fromList([...fill(salt), ...fill(password)]);
  final out = BytesBuilder(copy: false);
  while (out.length < n) {
    var a = hash.convert([...d, ...i]).bytes;
    for (var r = 1; r < iterations; r++) {
      a = hash.convert(a).bytes;
    }
    out.add(a);
    if (out.length >= n) break;
    final b = Uint8List.fromList(List.generate(v, (k) => a[k % a.length]));
    // Ogni blocco Ij = (Ij + B + 1) mod 2^(8v)
    for (var j = 0; j < i.length; j += v) {
      var carry = 1;
      for (var k = v - 1; k >= 0; k--) {
        final sum = i[j + k] + b[k] + carry;
        i[j + k] = sum & 0xff;
        carry = sum >> 8;
      }
    }
  }
  return Uint8List.sublistView(out.takeBytes(), 0, n);
}

Uint8List _pbkdf2(c.Hash prf, Uint8List password, Uint8List salt, int iterations, int length) {
  final hmac = c.Hmac(prf, password);
  final out = BytesBuilder(copy: false);
  var block = 1;
  while (out.length < length) {
    final first = hmac.convert([...salt, block >> 24, (block >> 16) & 0xff, (block >> 8) & 0xff, block & 0xff]).bytes;
    var u = first;
    final t = Uint8List.fromList(first);
    for (var r = 1; r < iterations; r++) {
      u = hmac.convert(u).bytes;
      for (var k = 0; k < t.length; k++) {
        t[k] ^= u[k];
      }
    }
    out.add(t);
    block++;
  }
  return Uint8List.sublistView(out.takeBytes(), 0, length);
}

// ------------------------------------------------------------------ BER/DER

class _Node {
  _Node(this.tag, this.encoded, this.value, this.children);

  final int tag;

  /// Codifica completa (tag + lunghezza + contenuto).
  final Uint8List encoded;

  /// Contenuto (solo per i tipi primitivi).
  final Uint8List value;
  final List<_Node> children;

  bool get constructed => tag & 0x20 != 0;

  static _Node parse(Uint8List bytes) {
    final (node, _) = _read(bytes, 0);
    return node;
  }

  static (_Node, int) _read(Uint8List b, int start) {
    var p = start;
    final tag = b[p++];
    if (tag & 0x1f == 0x1f) throw const FormatException('tag multi-byte');
    var len = b[p++];
    var indefinite = false;
    if (len == 0x80) {
      indefinite = true;
    } else if (len > 0x80) {
      final count = len & 0x7f;
      if (count > 4) throw const FormatException('lunghezza troppo grande');
      len = 0;
      for (var k = 0; k < count; k++) {
        len = (len << 8) | b[p++];
      }
    }

    if (tag & 0x20 == 0) {
      if (indefinite) throw const FormatException('primitivo a lunghezza indefinita');
      if (p + len > b.length) throw const FormatException('dati troncati');
      final value = Uint8List.sublistView(b, p, p + len);
      return (_Node(tag, Uint8List.sublistView(b, start, p + len), value, const []), p + len);
    }

    final children = <_Node>[];
    if (indefinite) {
      while (!(b[p] == 0 && b[p + 1] == 0)) {
        final (child, next) = _read(b, p);
        children.add(child);
        p = next;
      }
      p += 2;
    } else {
      final end = p + len;
      if (end > b.length) throw const FormatException('dati troncati');
      while (p < end) {
        final (child, next) = _read(b, p);
        children.add(child);
        p = next;
      }
    }
    return (_Node(tag, Uint8List.sublistView(b, start, p), Uint8List(0), children), p);
  }

  /// OCTET STRING, anche nella forma costruita a pezzi (BER).
  Uint8List get octets {
    if (!constructed) return value;
    final out = BytesBuilder(copy: false);
    for (final ch in children) {
      out.add(ch.octets);
    }
    return out.takeBytes();
  }

  int get integer {
    var v = 0;
    for (final x in value) {
      v = (v << 8) | x;
    }
    return v;
  }

  String get oid {
    if (tag != 0x06 || value.isEmpty) return '';
    final parts = <int>[value[0] ~/ 40, value[0] % 40];
    var acc = 0;
    for (final x in value.skip(1)) {
      acc = (acc << 7) | (x & 0x7f);
      if (x & 0x80 == 0) {
        parts.add(acc);
        acc = 0;
      }
    }
    return parts.join('.');
  }
}
