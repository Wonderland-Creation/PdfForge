/// Dialogo con la carta d'identità elettronica (CIE 3.0) via NFC.
///
/// Segue passo per passo il protocollo IAS-ECC usato dal software ufficiale
/// dell'Istituto Poligrafico e Zecca dello Stato, pubblicato con licenza
/// BSD a 3 clausole (vedi LICENZE.md):
/// - https://github.com/italia/cieid-android-sdk (Ias.kt)
/// - https://github.com/italia/cie-middleware-linux (IAS.cpp)
///
/// Dart puro: il telefono fornisce solo [CardLink], che scambia un comando.
/// Le prove usano una carta simulata (test/support/sim_cie.dart).
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:pointycastle/export.dart';

/// Invia un comando alla carta e restituisce la risposta, con i due byte di
/// stato in fondo.
typedef CardLink = Future<Uint8List> Function(Uint8List apdu);

enum CieError { notCie, wrongPin, blocked, protocol }

class CieException implements Exception {
  const CieException(this.error, {this.attempts, this.detail = ''});
  final CieError error;

  /// Tentativi rimasti dopo un PIN errato.
  final int? attempts;
  final String detail;

  @override
  String toString() => switch (error) {
        CieError.notCie => 'Questa carta non è una carta d\'identità elettronica',
        CieError.wrongPin => attempts == 1
            ? 'PIN errato: resta 1 solo tentativo'
            : 'PIN errato: restano $attempts tentativi',
        CieError.blocked => 'Il PIN della carta è bloccato: si sblocca con il PUK nell\'app CieID',
        CieError.protocol => 'La carta ha risposto in modo inatteso ($detail)',
      };
}

class _Reply {
  const _Reply(this.data, this.sw);
  final Uint8List data;
  final int sw;
  bool get ok => sw == 0x9000;
}

class CieCard {
  CieCard(this._link, {Uint8List Function(int length)? random, this.chunk = 128})
      : _random = random ?? _secureRandom;

  final CardLink _link;
  final Uint8List Function(int) _random;

  /// Byte letti per volta: con 128 le risposte stanno in un messaggio NFC
  /// corto, accettato da tutti i telefoni.
  final int chunk;

  static final _rng = Random.secure();
  static Uint8List _secureRandom(int n) =>
      Uint8List.fromList(List.generate(n, (_) => _rng.nextInt(256)));

  late Uint8List _g, _p, _q; // parametri Diffie-Hellman della carta
  late Uint8List _caModulus, _caAid, _caCar;
  late Uint8List _chipModulus, _chipExponent;
  late Uint8List _myPub, _cardPub;
  late Uint8List _kEnc, _kMac;
  late Uint8List _ssc;

  static final _aidIas = _hex('A0000000308000000009816001');
  static final _aidCie = _hex('A00000000039');
  static final _serial = _hex('2000000000000001'); // identificativo del lettore

  // ------------------------------------------------------------- passi

  /// Controlla che la carta sia una CIE e apre il canale cifrato.
  Future<void> open() async {
    // Alcuni chip non conoscono l'applicazione IAS per nome: per quelli si
    // riparte dalla radice della carta, come fa il programma per PC.
    final ias = await _plain([0x00, 0xA4, 0x04, 0x0C], _aidIas);
    if (!ias.ok) await _plain([0x00, 0xA4, 0x00, 0x00], const []);
    final cie = await _plain([0x00, 0xA4, 0x04, 0x0C], _aidCie);
    if (!cie.ok) throw const CieException(CieError.notCie);

    await _readDhParameters();
    await _readChipKey();
    await _readExternalAuthKey();
    await _exchangeKeys();
    await _authenticate();
  }

  /// Verifica il PIN completo di 8 cifre. Ogni errore consuma uno dei tre
  /// tentativi della carta.
  Future<void> verifyPin(String pin) async {
    if (!RegExp(r'^\d{8}$').hasMatch(pin)) {
      throw ArgumentError('Il PIN della CIE ha 8 cifre');
    }
    final r = await _secure([0x00, 0x20, 0x00, 0x81], pin.codeUnits);
    if (r.ok) return;
    if (r.sw & 0xFFF0 == 0x63C0 && r.sw & 0x0F > 0) {
      throw CieException(CieError.wrongPin, attempts: r.sw & 0x0F);
    }
    if (r.sw == 0x63C0 || r.sw == 0x6983) throw const CieException(CieError.blocked);
    throw _unexpected('PIN', r.sw);
  }

  /// Certificato del titolare (X.509 DER). Richiede il PIN.
  Future<Uint8List> readCertificate() async {
    final file = await _readFile(0x1003, _secure);
    final t = Tlv.read(file, 0);
    return Uint8List.sublistView(file, 0, t.end);
  }

  /// Firma RSA PKCS#1 v1.5 di un'impronta SHA-256. Richiede il PIN.
  Future<Uint8List> signSha256(List<int> digest) async {
    if (digest.length != 32) throw ArgumentError('impronta SHA-256 attesa');
    _expect(
        await _secure(
            [0x00, 0x22, 0x41, 0xA4], [..._tlv(0x80, [0x02]), ..._tlv(0x84, [0x81])]),
        'chiave di firma');
    final r = await _secure([0x00, 0x88, 0x00, 0x00],
        [..._hex('3031300D060960864801650304020105000420'), ...digest]);
    _expect(r, 'firma');
    return r.data;
  }

  // -------------------------------------------------- apertura del canale

  Future<void> _readDhParameters() async {
    Future<Uint8List?> part(int tag) async {
      final r = await _plain([0x00, 0xCB, 0x3F, 0xFF],
          [0x4D, 0x0A, 0x70, 0x08, 0xBF, 0xA1, 0x01, 0x04, 0xA3, 0x02, tag, 0x00]);
      return r.ok ? _find(r.data, tag) : null;
    }

    final g = await part(0x97), p = g == null ? null : await part(0x98);
    final q = p == null ? null : await part(0x99);
    if (g != null && p != null && q != null) {
      _g = g;
      _p = p;
      _q = q;
      return;
    }
    // Prime CIE: i tre valori si leggono solo insieme.
    final r = await _plain([0x00, 0xCB, 0x3F, 0xFF],
        [0x4D, 0x08, 0x70, 0x06, 0xBF, 0xA1, 0x01, 0x02, 0xA3, 0x80]);
    _expect(r, 'parametri');
    _g = _need(r.data, 0x97);
    _p = _need(r.data, 0x98);
    _q = _need(r.data, 0x99);
  }

  Future<void> _readChipKey() async {
    final file = await _readFile(0x1004, _plain);
    final parts = Tlv.children(Tlv.read(file, 0).value);
    if (parts.length < 2) throw const CieException(CieError.protocol, detail: 'chiave del chip');
    _chipModulus = _stripZeros(parts[0].value);
    _chipExponent = _stripZeros(parts[1].value);
  }

  Future<void> _readExternalAuthKey() async {
    final r = await _plain([0x00, 0xCB, 0x3F, 0xFF],
        [0x4D, 0x09, 0x70, 0x07, 0xBF, 0xA0, 0x04, 0x03, 0x7F, 0x49, 0x80]);
    _expect(r, 'chiave di autenticazione');
    _caModulus = _need(r.data, 0x81);
    _caCar = Uint8List.sublistView(_need(r.data, 0x5F20), 4);
    _caAid = Uint8List.sublistView(_need(r.data, 0x5F4C), 0, 6);
  }

  Future<void> _exchangeKeys() async {
    final q = _int(_q);
    Uint8List secret;
    do {
      secret = _random(_q.length);
      secret[secret.length - 1] |= 1;
    } while (_int(secret) >= q);
    _myPub = _rsa(_g, secret, _p);
    _expect(
        await _plain([0x00, 0x22, 0x41, 0xA6],
            [..._tlv(0x80, [0x9B]), ..._tlv(0x83, [0x81]), ..._tlv(0x91, _myPub)]),
        'scambio chiavi');
    final r = await _plain([0x00, 0xCB, 0x3F, 0xFF], [0x4D, 0x04, 0xA6, 0x02, 0x91, 0x00]);
    _expect(r, 'scambio chiavi');
    _cardPub = _need(r.data, 0x91);
    final shared = _rsa(_cardPub, secret, _p);
    Uint8List key(int n) => _sha([...shared, 0, 0, 0, n]).sublist(0, 16);
    _kEnc = key(1);
    _kMac = key(2);
    _ssc = Uint8List(8)..[7] = 1;
  }

  /// Autenticazione reciproca (Device Authentication with Privacy): il
  /// lettore si presenta con un certificato firmato dalla chiave pubblicata
  /// da IPZS, poi il chip dimostra di possedere la propria chiave.
  Future<void> _authenticate() async {
    const hash = 32;
    final holder = [0, 0, 0, 0, ..._serial];
    final body = <int>[
      0x8A, ..._caCar, ...holder, ..._caAid, 0x01, //
      ..._hex('2A8122F42A020401'), 0x04, ..._readerModulus, 0x00, 0x01, 0x00, 0x01,
    ];
    final fits = _caModulus.length - hash - 2;
    final signed =
        _rsa([0x6A, ...body.sublist(0, fits), ..._sha(body), 0xBC], _caExponent, _caModulus);
    final certificate = _tlv(0x7F21, [
      ..._tlv(0x5F37, signed),
      ..._tlv(0x5F38, body.sublist(fits)),
      ..._tlv(0x42, _caCar),
    ]);
    _expect(
        await _secure(
            [0x00, 0x22, 0x81, 0xB6], [..._tlv(0x80, [0x41]), ..._tlv(0x83, [0x84])]),
        'autenticazione 1');
    _expect(await _secure([0x00, 0x2A, 0x00, 0xAE], certificate), 'autenticazione 2');
    _expect(await _secure([0x00, 0x22, 0x81, 0xA4], _tlv(0x83, holder)), 'autenticazione 3');
    final challenge = await _secure([0x00, 0x84, 0x00, 0x00], const [], le: 8);
    _expect(challenge, 'autenticazione 4');

    final pad = _random(_readerModulus.length - hash - 2);
    final proof = _rsa([
      0x6A,
      ...pad,
      ..._sha([...pad, ..._myPub, ..._serial, ...challenge.data, ..._cardPub, ..._g, ..._p, ..._q]),
      0xBC,
    ], _readerExponent, _readerModulus);
    _expect(await _secure([0x00, 0x82, 0x00, 0x00], [..._serial, ...proof]), 'autenticazione 5');

    _expect(
        await _secure(
            [0x00, 0x22, 0x41, 0xA4], [..._tlv(0x84, [0x82]), ..._tlv(0x80, [0x9B])]),
        'autenticazione 6');
    final mine = _random(8);
    final answer = await _secure([0x00, 0x88, 0x00, 0x00], mine);
    _expect(answer, 'autenticazione 7');
    if (answer.data.length < 8 + _chipModulus.length) {
      throw const CieException(CieError.protocol, detail: 'autenticazione del chip');
    }
    final chipSerial = answer.data.sublist(0, 8);
    final clear = _rsa(answer.data.sublist(8), _chipExponent, _chipModulus);
    final chipPad = clear.sublist(1, clear.length - hash - 1);
    final expected =
        _sha([...chipPad, ..._cardPub, ...chipSerial, ...mine, ..._myPub, ..._g, ..._p, ..._q]);
    if (clear.first != 0x6A ||
        clear.last != 0xBC ||
        !_same(expected, clear.sublist(clear.length - hash - 1, clear.length - 1))) {
      throw const CieException(CieError.protocol, detail: 'il chip non è autentico');
    }
    _ssc = Uint8List.fromList(
        [...challenge.data.sublist(challenge.data.length - 4), ...mine.sublist(4)]);
  }

  // --------------------------------------------------------------- comandi

  Future<Uint8List> _readFile(
      int id, Future<_Reply> Function(List<int> head, List<int> data, {int? le}) send) async {
    _expect(await send([0x00, 0xA4, 0x02, 0x04], [id >> 8, id & 0xFF]), 'file');
    final out = BytesBuilder();
    while (true) {
      final head = [0x00, 0xB0, out.length >> 8, out.length & 0xFF];
      var r = await send(head, const [], le: chunk);
      if (r.sw >> 8 == 0x6C) r = await send(head, const [], le: r.sw & 0xFF);
      if (r.ok && r.data.isNotEmpty) {
        out.add(r.data);
        continue;
      }
      if (r.sw == 0x6282) out.add(r.data); // ultima parte del file
      if (r.ok || r.sw == 0x6282 || r.sw == 0x6B00) return out.toBytes();
      throw _unexpected('lettura', r.sw);
    }
  }

  Future<_Reply> _exchange(List<int> apdu) async {
    final raw = await _link(Uint8List.fromList(apdu));
    if (raw.length < 2) throw const CieException(CieError.protocol, detail: 'risposta vuota');
    return _Reply(Uint8List.sublistView(raw, 0, raw.length - 2),
        raw[raw.length - 2] << 8 | raw[raw.length - 1]);
  }

  /// Completa le risposte che la carta spezza in più parti (61xx).
  Future<_Reply> _collect(_Reply first) async {
    if (first.sw >> 8 != 0x61) return first;
    final out = BytesBuilder()..add(first.data);
    var sw = first.sw;
    while (sw >> 8 == 0x61) {
      final more = await _exchange([0x00, 0xC0, 0x00, 0x00, sw & 0xFF]);
      out.add(more.data);
      sw = more.sw;
    }
    return _Reply(out.toBytes(), sw);
  }

  Future<_Reply> _plain(List<int> head, List<int> data, {int? le}) async {
    final tail = [if (le != null) le & 0xFF];
    if (data.isEmpty) return _collect(await _exchange([...head, ...tail]));
    for (var i = 0;; i += 255) {
      final part = data.sublist(i, min(i + 255, data.length));
      final last = i + part.length == data.length;
      final cla = last ? head[0] : head[0] | 0x10;
      final r = await _exchange([cla, ...head.skip(1), part.length, ...part, ...tail]);
      if (last) return _collect(r);
      _expect(r, 'comando in più parti');
    }
  }

  /// Comando nel canale cifrato (Secure Messaging, 3DES + MAC).
  Future<_Reply> _secure(List<int> head, List<int> data, {int? le}) async {
    for (var i = 0;; i += 0xE7) {
      final part = data.sublist(i, min(i + 0xE7, data.length));
      final last = i + part.length == data.length;
      final cla = last ? head[0] : head[0] | 0x10;
      final r = await _secureOne([cla, ...head.skip(1)], part, last ? le : null);
      if (last) return r;
      _expect(r, 'comando in più parti');
    }
  }

  Future<_Reply> _secureOne(List<int> head, List<int> data, int? le) async {
    _nextSsc();
    final cla = [head[0] | 0x0C, ...head.skip(1)];
    final fields = <int>[];
    if (data.isNotEmpty) {
      final enc = _des(_kEnc, _isoPad(data), true);
      fields.addAll(head[1].isEven ? _tlv(0x87, [0x01, ...enc]) : _tlv(0x85, enc));
    }
    if (le != null) fields.addAll(_tlv(0x97, [le & 0xFF]));
    final mac = _mac(_kMac, [..._isoPad([..._ssc, ...cla]), ...fields]);
    fields.addAll(_tlv(0x8E, mac));
    final raw = await _collect(await _exchange([...cla, fields.length, ...fields, 0x00]));
    return _openReply(raw);
  }

  _Reply _openReply(_Reply raw) {
    _nextSsc();
    // Un errore senza dati protetti arriva in chiaro.
    if (raw.data.isEmpty) {
      if (raw.ok) throw const CieException(CieError.protocol, detail: 'risposta non protetta');
      return raw;
    }
    final covered = <int>[];
    var sw = raw.sw;
    Uint8List? enc, mac;
    for (final t in Tlv.children(raw.data)) {
      if (t.tag == 0x8E) {
        mac = t.value;
        continue;
      }
      if (t.tag == 0x87) enc = Uint8List.sublistView(t.value, 1);
      if (t.tag == 0x85) enc = t.value;
      if (t.tag == 0x99 && t.value.length == 2) sw = t.value[0] << 8 | t.value[1];
      covered.addAll(t.raw);
    }
    if (mac == null || !_same(mac, _mac(_kMac, [..._ssc, ...covered]))) {
      throw const CieException(CieError.protocol, detail: 'controllo di integrità');
    }
    return _Reply(enc == null ? Uint8List(0) : _isoUnpad(_des(_kEnc, enc, false)), sw);
  }

  void _nextSsc() {
    for (var i = _ssc.length - 1; i >= 0; i--) {
      _ssc[i] = (_ssc[i] + 1) & 0xFF;
      if (_ssc[i] != 0) return;
    }
  }

  static void _expect(_Reply r, String step) {
    if (!r.ok) throw _unexpected(step, r.sw);
  }

  static CieException _unexpected(String step, int sw) => CieException(CieError.protocol,
      detail: '$step, codice ${sw.toRadixString(16).padLeft(4, '0')}');

  static Uint8List? _find(Uint8List data, int tag) {
    for (final t in Tlv.children(data)) {
      if (t.tag == tag) return t.value;
      if (t.constructed) {
        final v = _find(t.value, tag);
        if (v != null) return v;
      }
    }
    return null;
  }

  static Uint8List _need(Uint8List data, int tag) =>
      _find(data, tag) ??
      (throw CieException(CieError.protocol, detail: 'manca il dato ${tag.toRadixString(16)}'));

  // Chiavi del lettore pubblicate da IPZS nel codice della CIE: sono uguali
  // per tutti i lettori e non proteggono nulla di segreto.
  static final _readerModulus = _hex(
    'ba2837ab4c6bb827577bff4eb7b1e49cdde0f16614d1ef24c1b75cf70fb12cd18f4d14e2814ba4877ea800e175906076'
    'b562ba535973c5d8b378051d8afc7407a1d919529e03c106cda18d699afb0d8ab4fddd9dc719159a50de9468f02ab103'
    'e282a50e716ec23cda5bfc4a232b09a4b2c70745939549099b4483cbae62d0099674dbf6f39b7223a99d88e33f1a0cde'
    'deebbdc35517abe9880aab240e1ea166283a274a9ad93b4b1d19f3679f3e8b5ff6a1e0ed736e84d5abe03c59e7346b42'
    '18755d75366cbf4136f0a26c3dc70a69abaaf66e13a1b2faad052ca6ec9c51e2aed14d16e090254dc3f64ea2bd8a836b'
    'ba99defacba3a613aeedd93a9615273d');
  static final _readerExponent = _hex(
    '4716c2a38ccc7a07b415eb1a6175f2aaa0e49ceaf1ba75cba09a684b04d8111879d3e2ccd8b94d3c5cf6c55753f0ed95'
    '87910b3c77258a01460fe84c2ede5764eebe9c37fb95cd69ceaf09f4b1357c276314ab43ec5b3cefb0403f868f688e2e'
    'c09a4973e987756f8da7a101a2ca75a54a8c4ccf9a1b6147e4de56423af70b2067179c5eeb646867863478d752c7f412'
    'db277541575aa0619d30bccc8d87e6170b33439a2c93f2d97e18c0a82343a6012a5bb1822808f01b5cfd85673ac0964c'
    '5f3cfd2daf8142359764a9adb9e3f76db613461c1bc913dc9ac0ab50d365f77cb93194c98aa966d89cdd555125a5e59e'
    'cf4fa3f0c3fd610cd3d056439338fd81');
  static final _caExponent = _hex(
    '186b31488c25dcf85d953d3630c0d073ba1c6aa24581ad254f3b6719c5d72cca3e5cdc5a1e5316578d75954ff73b237b'
    '532c9f8de4a2c4c911385a23e63e33e47ee45e66efd49b18e02cff87598c39109e8f86a66bc330249ce3fcad655dcdbf'
    '98c9c5e479321af53b517d041061880a647bbe0ff813683470e6c50094ce81d064e204e351bd3ae0a7947d8e91c3fd5c'
    '0a15233c349a5215a4e66e21c5d33498e71991ea24473b29f1475f6fd9be3996e19bd474fad1b41ea0dcd2fc16c9bffa'
    '071bfec1b22415184811c1985fbfe3e7b4f44a4b3c8dfab4d90cecfc5e608d673e6762c62cb798341271149ba688162e'
    'c7d0e3468f65a94ab4ad1ab67e37bfc1');
}

// ------------------------------------------------------------------- calcoli

Uint8List _hex(String s) => Uint8List.fromList(
    [for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

BigInt _int(List<int> bytes) {
  var r = BigInt.zero;
  for (final b in bytes) {
    r = r << 8 | BigInt.from(b);
  }
  return r;
}

/// base^exponent mod modulus, su tanti byte quanti ne ha il modulo.
Uint8List _rsa(List<int> base, List<int> exponent, List<int> modulus) {
  var v = _int(base).modPow(_int(exponent), _int(modulus));
  final out = Uint8List(modulus.length);
  final mask = BigInt.from(0xFF);
  for (var i = out.length - 1; i >= 0; i--) {
    out[i] = (v & mask).toInt();
    v >>= 8;
  }
  return out;
}

Uint8List _sha(List<int> data) => Uint8List.fromList(sha256.convert(data).bytes);

Uint8List _isoPad(List<int> data) {
  final out = Uint8List((data.length ~/ 8 + 1) * 8)..setAll(0, data);
  out[data.length] = 0x80;
  return out;
}

Uint8List _isoUnpad(Uint8List data) {
  var i = data.length - 1;
  while (i >= 0 && data[i] == 0) {
    i--;
  }
  if (i < 0 || data[i] != 0x80) {
    throw const CieException(CieError.protocol, detail: 'riempimento dei dati');
  }
  return data.sublist(0, i);
}

/// 3DES-CBC con vettore iniziale nullo; [key] di 8 o 16 byte.
Uint8List _des(Uint8List key, Uint8List data, bool encrypt) {
  if (data.length % 8 != 0) {
    throw const CieException(CieError.protocol, detail: 'lunghezza dei dati');
  }
  final full = key.length == 8 ? [...key, ...key, ...key] : [...key, ...key.sublist(0, 8)];
  final c = CBCBlockCipher(DESedeEngine())
    ..init(encrypt, ParametersWithIV(DESedeParameters(Uint8List.fromList(full)), Uint8List(8)));
  final out = Uint8List(data.length);
  for (var i = 0; i < data.length; i += 8) {
    c.processBlock(data, i, out, i);
  }
  return out;
}

/// Retail MAC (ISO 9797-1, algoritmo 3).
Uint8List _mac(Uint8List key, List<int> data) {
  final k1 = key.sublist(0, 8), k2 = key.sublist(8, 16);
  final first = _des(k1, _isoPad(data), true);
  return _des(k1, _des(k2, first.sublist(first.length - 8), false), true);
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

Uint8List _stripZeros(Uint8List v) {
  var i = 0;
  while (i < v.length - 1 && v[i] == 0) {
    i++;
  }
  return Uint8List.sublistView(v, i);
}

List<int> _tlv(int tag, List<int> value) {
  final n = value.length;
  return [
    if (tag > 0xFF) tag >> 8,
    tag & 0xFF,
    if (n > 0xFF) ...[0x82, n >> 8] else if (n > 0x7F) 0x81,
    n & 0xFF,
    ...value,
  ];
}

/// Un elemento BER-TLV.
class Tlv {
  Tlv._(this.tag, this.constructed, this.value, this.raw, this.end);
  final int tag;
  final bool constructed;
  final Uint8List value;
  final Uint8List raw;
  final int end;

  static Tlv read(Uint8List d, int start) {
    try {
      var i = start;
      final first = d[i++];
      var tag = first;
      if (first & 0x1F == 0x1F) {
        do {
          tag = tag << 8 | d[i];
        } while (d[i++] & 0x80 != 0);
      }
      var len = d[i++];
      if (len > 0x80) {
        final n = len - 0x80;
        len = 0;
        for (var k = 0; k < n; k++) {
          len = len << 8 | d[i++];
        }
      }
      return Tlv._(tag, first & 0x20 != 0, Uint8List.sublistView(d, i, i + len),
          Uint8List.sublistView(d, start, i + len), i + len);
    } on RangeError {
      throw const CieException(CieError.protocol, detail: 'dati incompleti');
    }
  }

  static List<Tlv> children(Uint8List d) {
    final out = <Tlv>[];
    for (var i = 0; i < d.length;) {
      final t = read(d, i);
      out.add(t);
      i = t.end;
    }
    return out;
  }
}

/// Nome e cognome del titolare, dal certificato della CIE (il nome comune
/// contiene il codice fiscale). Null se non ci sono.
String? cieHolderName(Uint8List certificate) {
  final fields = Tlv.children(Tlv.children(Tlv.read(certificate, 0).value).first.value);
  final subject = fields[fields.first.tag == 0xA0 ? 5 : 4];
  String? get(int id) {
    for (final set in Tlv.children(subject.value)) {
      for (final pair in Tlv.children(set.value)) {
        final kv = Tlv.children(pair.value);
        final oid = kv.first.value;
        if (oid.length == 3 && oid[0] == 0x55 && oid[1] == 0x04 && oid[2] == id) {
          return kv[1].tag == 0x0C ? utf8.decode(kv[1].value) : latin1.decode(kv[1].value);
        }
      }
    }
    return null;
  }

  final name = [get(0x2A), get(0x04)].whereType<String>().join(' ').trim();
  return name.isEmpty ? null : name;
}
