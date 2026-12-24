/// Carta d'identità elettronica simulata: risponde ai comandi come una CIE,
/// controllando firme, MAC e PIN. Serve a provare CieCard senza la carta.
///
/// Le chiavi qui dentro sono di prova e non corrispondono ad alcuna carta.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:pointycastle/export.dart';

class SimCie {
  SimCie({
    required this.modulus,
    required this.privateExponent,
    required this.certificate,
    this.pin = '12345678',
    this.knowsIasByName = true,
    this.splitDhParameters = true,
    this.shortEndOfFile = false,
    this.lengthOnlyFirst = false,
    int seed = 1,
  }) : _rng = Random(seed);

  /// Chiave RSA usata sia come chiave del chip sia come chiave di firma.
  final BigInt modulus, privateExponent;
  final Uint8List certificate;
  final String pin;

  /// Falso: come i chip NXP, l'applicazione IAS non si seleziona per nome.
  final bool knowsIasByName;

  /// Falso: come i primi chip Gemalto, i parametri si leggono solo insieme.
  final bool splitDhParameters;

  /// Vero: la fine del file si annuncia con 6282 invece che con 9000.
  final bool shortEndOfFile;

  /// Vero: le risposte lunghe iniziano con 61xx senza dati.
  final bool lengthOnlyFirst;

  final Random _rng;
  int attempts = 3;
  bool pinOk = false;
  bool authenticated = false;
  int commands = 0;

  final _pending = <int>[];
  final _chain = <int>[];
  Uint8List _file = Uint8List(0);
  int _key = 0;
  bool _signAlgorithm = false;
  Uint8List? _readerPub, _cardPub, _kEnc, _kMac, _ssc, _challenge;
  BigInt? _readerKey;
  bool _readerChecked = false;

  static final BigInt _ca = _big(
    'd72eccba6cd67989a709d832602ea5914cc9476104d608471f918c3b6630b81ae011ad7687b09ea6419cde92353e25a5'
    '820572d164aaab4266f5babc6ddbeb404e9033b76eeb34775b62312daee43c59dad4c0f79652cfe83eba3317a9eee654'
    '96753c3860397983e881fbd5e478a0fa5950fc072e4a8c1a56bbbbc5a4b793ac096ac4cec781d793a739ebec28b5452f'
    'cb28c46566287bdaf2b3606141008908d33363f173c9f78db1931da7e33e0e899ea435dcc6d1df2d9afa7d83ec6257d8'
    'f8d96cd74c9b5945d6dea97ad11bd3eae7fb431ed129fba184d08666963d0dd79e84a7473b3250d69857e76c5f64aec0'
    'cb724f975bf352cae483829bf6d5cf57');
  static final BigInt _caExp = _big(
    'a3ff98734f2b8d7d88bef358f15c5d51f582bebe8ec5cc275919a55be028c9756e99242f63397a24d3cb62830ffc4302'
    'e728088c53e47a3136e6bc670d2861a3375b7654f689ef6e7ce794374cea04d1d945c2eb088d015ab585a3c7e546256e'
    '4efaa03016a6066006ac630c63ac1a3bc4f679d1383cc13621c4927cdc96a5b2cade2142c686bb43d10063a4f285fc77'
    'eaef1da6ba30be2aa507e2ac62d041382984659d52837bb4f72b5b5a12add6deb2c15d9560e84f79865668d79ae34787'
    '5aa384d412c43973453461013bd97a81aa24539a08ef405a6309f01d8320bcc4009064b0ab4fc1dc77d19ea0e37172ad'
    'dcfcc9478f467a5c493974acb07ac581');
  static final BigInt _p = _big(
    '87aa8b9c0bef2dbc607981056c2faa29e269f2b6d4588ddb2dcb55216888e517180c54369e9f7364a5aec3eab87bf9c4'
    'ed5dfb58fe57ea6d30e724aac262b738c04458f04847eca4fc02bf0a05bb91beb6c20fbb1a695e5eae5af7e916895fc6'
    '061c1384e260394e1afd933fe0f33e04454e5a85ced758b290a3fbc5e7afc46e6038eb2a95164083ded912bb80476903'
    'b74a5368decb8e272842b24e23815847138bc53327c6fae0c6032bee703369f2b5ab6a7a3ae6a1d99a3efde4f21a73b8'
    'be24d70b6466e8108d85c6723d9722f1a6bcc55efe0cc2d5ae852bbc103edf23df790b59b0812917d92cb240c7b40f70'
    'e5e027e8014e2f2fd38c5e20792a3a61');
  static final BigInt _g = _big(
    '005481cfdca09207091ed061302dc37bf2d2582c5ddbc753b0c3a476e802c339da52e9105b71bca9e23aff2a58b17571'
    '0819359bdd82ba58aac593353892966b323b0159717b82b00ab3566a2012cc3ed77d8b15e27187c7fbc86447ad9fc053'
    '4f9625468d34769a4938209a830e24fd20c28b91c6a2bdc0a9ade22dead821b86f661c291a908ce4419e6967dc4574ef'
    '81a84d44fc3cc9483cc0fbe5b996df313d118e45b45822c805c34f994dce3ad0116385a6a200fa4b95b2a6848ac27c50'
    '764c72a79e16fee62ecead72a6396e38d7976e884fd6cc30cfacd57ce472d4d3586be6357c943c8a64d7ef34cbc85e8a'
    '3ca7c18cbc8037333cb1f5379c7820f6');
  static final BigInt _q = _big(
    'ee91b6d2b5a4b460f50d48ce06d8e628268c29cf6735c74895ceb74d03f08feb');
  static const _car = [0x00, 0x00, 0x00, 0x01, 0x20, 0x16, 0x00, 0x01];
  static const _caAid = [0xA0, 0x00, 0x00, 0x00, 0x00, 0x39];
  static const _serial = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88];

  Uint8List transceive(Uint8List apdu) {
    commands++;
    if (apdu[1] == 0xC0) return _emit(apdu.length > 4 && apdu[4] != 0 ? apdu[4] : 256);
    _pending.clear();
    final secure = apdu[0] & 0x0C == 0x0C;
    final lc = apdu.length > 5 ? apdu[4] : 0;
    var data = apdu.sublist(5 > apdu.length ? apdu.length : 5, lc == 0 ? min(5, apdu.length) : 5 + lc);
    int? le;
    if (lc == 0 && apdu.length == 5) le = apdu[4];
    if (lc != 0 && apdu.length == 6 + lc) le = apdu.last;
    if (!secure) {
      final (out, sw) = _chained(apdu, data, le);
      return _reply(out, sw);
    }
    // --- comando protetto
    if (_kEnc == null) return _reply(const [], 0x6985);
    _step();
    final fields = _parse(data);
    final covered = [for (final f in fields) if (f.$1 != 0x8E) ...f.$3];
    final mac = fields.last.$2;
    final head = _pad([..._ssc!, ...apdu.sublist(0, 4)]);
    if (base64.encode(_retailMac([...head, ...covered])) != base64.encode(mac)) {
      _kEnc = null;
      return _reply(const [], 0x6988);
    }
    var clear = Uint8List(0);
    le = null;
    for (final f in fields) {
      if (f.$1 == 0x87) clear = _unpad(_cipher(_kEnc!, f.$2.sublist(1), false));
      if (f.$1 == 0x85) clear = _unpad(_cipher(_kEnc!, f.$2, false));
      if (f.$1 == 0x97) le = f.$2[0];
    }
    if ((apdu[1].isEven && fields.any((f) => f.$1 == 0x85)) ||
        (apdu[1].isOdd && fields.any((f) => f.$1 == 0x87))) {
      return _reply(const [], 0x6987);
    }
    Uint8List? nextSsc;
    final (out, sw) = _chained(apdu, clear, le, onSsc: (v) => nextSsc = v);
    _step();
    final body = <int>[
      if (out.isNotEmpty) ..._t(0x87, [0x01, ..._cipher(_kEnc!, _pad(out), true)]),
      ..._t(0x99, [sw >> 8, sw & 0xFF]),
    ];
    body.addAll(_t(0x8E, _retailMac([..._ssc!, ...body])));
    if (nextSsc != null) _ssc = nextSsc;
    return _reply(body, 0x9000);
  }

  (List<int>, int) _chained(Uint8List apdu, Uint8List data, int? le,
      {void Function(Uint8List)? onSsc}) {
    _chain.addAll(data);
    if (apdu[0] & 0x10 != 0) return (const [], 0x9000);
    final all = Uint8List.fromList(_chain);
    _chain.clear();
    return _run(apdu[1], apdu[2] << 8 | apdu[3], all, le, onSsc);
  }

  (List<int>, int) _run(
      int ins, int p, Uint8List d, int? le, void Function(Uint8List)? onSsc) {
    final fields = {0x22, 0x2A}.contains(ins) || ins == 0xCB && d.isNotEmpty
        ? {for (final f in _parse(d)) f.$1: f.$2}
        : const <int, Uint8List>{};
    switch ((ins, p)) {
      case (0xA4, 0x0000):
        return (const [], 0x9000);
      case (0xA4, 0x040C):
        final name = _hexOf(d);
        if (name == 'a00000000039') return (const [], 0x9000);
        return (const [], name == 'a0000000308000000009816001' && knowsIasByName ? 0x9000 : 0x6A82);
      case (0xA4, 0x0204):
        final id = d[0] << 8 | d[1];
        if (id == 0x1003 && !pinOk) return (const [], 0x6982);
        final f = switch (id) {
          0x1001 => utf8.encode('000000000000'),
          0x1003 => certificate,
          0x1004 => Uint8List.fromList(_t(0x30, [
              ..._t(0x02, [0, ..._bytes(modulus, 256)]),
              ..._t(0x02, [1, 0, 1]),
            ])),
          _ => null,
        };
        if (f == null) return (const [], 0x6A82);
        _file = Uint8List.fromList(f);
        return (_t(0x62, _t(0x80, [f.length >> 8, f.length & 0xFF])), 0x9000);
      case (0xB0, _):
        if (p >= _file.length) return (const [], 0x6B00);
        final n = le == null || le == 0 ? 256 : le;
        final end = min(p + n, _file.length);
        return (_file.sublist(p, end), shortEndOfFile && p + n > _file.length ? 0x6282 : 0x9000);
      case (0xCB, 0x3FFF):
        return _getData(_hexOf(d));
      case (0x22, 0x41A6):
        if (fields[0x80]?[0] != 0x9B || fields[0x83]?[0] != 0x81) return (const [], 0x6A88);
        _readerPub = fields[0x91];
        final x = _number(32) % _q;
        _cardPub = _bytes(_g.modPow(x, _p), 256);
        final shared = _bytes(_int(_readerPub!).modPow(x, _p), 256);
        _kEnc = _sha([...shared, 0, 0, 0, 1]).sublist(0, 16);
        _kMac = _sha([...shared, 0, 0, 0, 2]).sublist(0, 16);
        _ssc = Uint8List(8)..[7] = 1;
        return (const [], 0x9000);
      case (0x22, 0x81B6):
        return (const [], fields[0x80]?[0] == 0x41 && fields[0x83]?[0] == 0x84 ? 0x9000 : 0x6A88);
      case (0x2A, 0x00AE):
        return (const [], _checkReader(d) ? 0x9000 : 0x6300);
      case (0x22, 0x81A4):
        return (const [],
            _readerChecked && _hexOf(fields[0x83]!) == '000000002000000000000001' ? 0x9000 : 0x6A88);
      case (0x84, 0x0000):
        _challenge = Uint8List.fromList(List.generate(le ?? 8, (_) => _rng.nextInt(256)));
        return (_challenge!, 0x9000);
      case (0x82, 0x0000):
        final m = _bytes(_int(d.sublist(8)).modPow(BigInt.from(65537), _readerKey!), 256);
        final h = _sha([
          ...m.sublist(1, 223), ..._readerPub!, ...d.sublist(0, 8), ..._challenge!, ..._cardPub!, //
          ..._bytes(_g, 256), ..._bytes(_p, 256), ..._bytes(_q, 32),
        ]);
        authenticated =
            m.first == 0x6A && m.last == 0xBC && _hexOf(m.sublist(223, 255)) == _hexOf(h);
        return (const [], authenticated ? 0x9000 : 0x6300);
      case (0x22, 0x41A4):
        _key = fields[0x84]![0];
        _signAlgorithm = fields[0x80]![0] == 0x02;
        return (const [], 0x9000);
      case (0x88, 0x0000) when _key == 0x82 && authenticated && d.length == 8:
        final pad = List.generate(222, (_) => _rng.nextInt(256));
        final h = _sha([
          ...pad, ..._cardPub!, ..._serial, ...d, ..._readerPub!, //
          ..._bytes(_g, 256), ..._bytes(_p, 256), ..._bytes(_q, 32),
        ]);
        onSsc?.call(Uint8List.fromList([..._challenge!.sublist(4), ...d.sublist(4)]));
        return ([..._serial, ..._private([0x6A, ...pad, ...h, 0xBC])], 0x9000);
      case (0x88, 0x0000) when _key == 0x81 && _signAlgorithm:
        if (!pinOk) return (const [], 0x6982);
        return (_private([0, 1, ...List.filled(253 - d.length, 0xFF), 0, ...d]), 0x9000);
      case (0x20, 0x0081):
        if (!authenticated) return (const [], 0x6982);
        if (attempts == 0) return (const [], 0x6983);
        if (utf8.decode(d) == pin) {
          attempts = 3;
          pinOk = true;
          return (const [], 0x9000);
        }
        attempts--;
        return (const [], 0x63C0 | attempts);
      default:
        return (const [], 0x6D00);
    }
  }

  (List<int>, int) _getData(String what) {
    List<int> dh(List<int> inner) => _t(0x70, _t(0xBFA101, _t(0xA3, inner)));
    final g = _t(0x97, _bytes(_g, 256)), p = _t(0x98, _bytes(_p, 256)), q = _t(0x99, _bytes(_q, 32));
    return switch (what) {
      '4d0a7008bfa10104a3029700' when splitDhParameters => (dh(g), 0x9000),
      '4d0a7008bfa10104a3029800' when splitDhParameters => (dh(p), 0x9000),
      '4d0a7008bfa10104a3029900' when splitDhParameters => (dh(q), 0x9000),
      '4d087006bfa10102a380' when !splitDhParameters => (dh([...g, ...p, ...q]), 0x9000),
      '4d097007bfa004037f4980' => (
          _t(
              0x70,
              _t(
                  0xBFA004,
                  _t(0x7F49, [
                    ..._t(0x81, _bytes(_ca, 256)),
                    ..._t(0x82, _bytes(_caExp, 256)),
                    ..._t(0x5F20, [0, 0, 0, 0, ..._car]),
                    ..._t(0x5F4C, [..._caAid, 0x01]),
                  ]))),
          0x9000
        ),
      '4d04a6029100' when _cardPub != null => (_t(0xA6, _t(0x91, _cardPub!)), 0x9000),
      _ => (const [], 0x6A88),
    };
  }

  /// Controlla il certificato del lettore e ne ricava la chiave pubblica.
  bool _checkReader(Uint8List d) {
    final cert = {for (final f in _parse(_parse(d).first.$2)) f.$1: f.$2};
    final m = _bytes(_int(cert[0x5F37]!).modPow(_caExp, _ca), 256);
    final body = [...m.sublist(1, 223), ...cert[0x5F38]!];
    if (m.first != 0x6A || m.last != 0xBC) return false;
    if (_hexOf(m.sublist(223, 255)) != _hexOf(_sha(body))) return false;
    if (_hexOf(cert[0x42]!) != _hexOf(_car) || body.length != 1 + 8 + 12 + 7 + 9 + 256 + 4) return false;
    _readerKey = _int(body.sublist(37, 37 + 256));
    return _readerChecked = true;
  }

  // ------------------------------------------------------------- trasporto

  Uint8List _reply(List<int> data, int sw) {
    if (data.length <= 256 && !(lengthOnlyFirst && data.length > 200)) {
      return Uint8List.fromList([...data, sw >> 8, sw & 0xFF]);
    }
    _pending.addAll(data);
    if (lengthOnlyFirst) return Uint8List.fromList([0x61, min(data.length, 256) & 0xFF]);
    return _emit(256);
  }

  Uint8List _emit(int n) {
    final part = _pending.sublist(0, min(n, _pending.length));
    _pending.removeRange(0, part.length);
    return Uint8List.fromList([
      ...part,
      if (_pending.isEmpty) ...[0x90, 0x00] else ...[0x61, min(_pending.length, 256) & 0xFF],
    ]);
  }

  void _step() {
    final v = _int(_ssc!) + BigInt.one;
    _ssc = _bytes(v, 8);
  }

  // ---------------------------------------------------------------- calcoli

  Uint8List _private(List<int> m) => _bytes(_int(m).modPow(privateExponent, modulus), 256);

  BigInt _number(int n) => _int(List.generate(n, (_) => _rng.nextInt(256)));

  Uint8List _retailMac(List<int> data) {
    Uint8List twice(Uint8List k) => Uint8List.fromList([...k, ...k]);
    final a = twice(_kMac!.sublist(0, 8)), b = twice(_kMac!.sublist(8));
    final chain = _cipher(a, _pad(data), true);
    return _cipher(a, _cipher(b, chain.sublist(chain.length - 8), false), true);
  }
}

BigInt _big(String hex) => BigInt.parse(hex, radix: 16);
BigInt _int(List<int> b) => b.isEmpty ? BigInt.zero : BigInt.parse(_hexOf(b), radix: 16);
String _hexOf(List<int> b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
Uint8List _bytes(BigInt v, int n) {
  final h = v.toRadixString(16).padLeft(n * 2, '0');
  return Uint8List.fromList(
      [for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);
}

Uint8List _sha(List<int> d) => Uint8List.fromList(sha256.convert(d).bytes);
Uint8List _pad(List<int> d) =>
    Uint8List.fromList([...d, 0x80, ...List.filled((7 - d.length) % 8, 0)]);
Uint8List _unpad(Uint8List d) => d.sublist(0, d.lastIndexOf(0x80));
Uint8List _cipher(Uint8List key, List<int> d, bool enc) {
  final c = CBCBlockCipher(DESedeEngine())
    ..init(
        enc,
        ParametersWithIV(
            DESedeParameters(Uint8List.fromList([...key, ...key.sublist(0, 8)])), Uint8List(8)));
  final src = Uint8List.fromList(d), out = Uint8List(d.length);
  for (var i = 0; i < d.length; i += 8) {
    c.processBlock(src, i, out, i);
  }
  return out;
}

List<int> _t(int tag, List<int> v) => [
      if (tag > 0xFFFF) tag >> 16,
      if (tag > 0xFF) tag >> 8 & 0xFF,
      tag & 0xFF,
      if (v.length > 0xFF) ...[0x82, v.length >> 8] else if (v.length > 0x7F) 0x81,
      v.length & 0xFF,
      ...v,
    ];

List<(int, Uint8List, Uint8List)> _parse(Uint8List d) {
  final out = <(int, Uint8List, Uint8List)>[];
  for (var i = 0; i < d.length;) {
    final start = i;
    var tag = d[i++];
    if (tag & 0x1F == 0x1F) {
      do {
        tag = tag << 8 | d[i];
      } while (d[i++] & 0x80 != 0);
    }
    var n = d[i++];
    if (n == 0x81) {
      n = d[i++];
    } else if (n == 0x82) {
      n = d[i] << 8 | d[i + 1];
      i += 2;
    }
    out.add((tag, d.sublist(i, i + n), d.sublist(start, i + n)));
    i += n;
  }
  return out;
}
