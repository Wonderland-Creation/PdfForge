// Firma con la carta d'identità elettronica, su una carta simulata che
// controlla ogni comando come fa il chip (test/support/sim_cie.dart).
// Il certificato di prova lo crea la pipeline di GitHub Actions.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_document/pdf_document.dart';
import 'package:pdfforge/services/cie_card.dart';
import 'package:pdfforge/services/cie_identity.dart';
import 'package:pointycastle/asn1.dart';

import 'support/sim_cie.dart';

/// Modulo ed esponente privato da una chiave PKCS#8.
(BigInt, BigInt) _key(Uint8List pkcs8) {
  final outer = ASN1Parser(pkcs8).nextObject() as ASN1Sequence;
  final inner = ASN1Parser((outer.elements![2] as ASN1OctetString).octets!).nextObject();
  final n = (inner as ASN1Sequence).elements!;
  return ((n[1] as ASN1Integer).integer!, (n[3] as ASN1Integer).integer!);
}

void main() {
  final cert = File('test/fixtures/cie.der'), key = File('test/fixtures/cie.key');
  final skip = cert.existsSync() ? null : 'certificati di prova assenti';

  SimCie sim({bool nxp = false, bool gemalto = false, bool eof = false, bool late = false}) {
    final (n, d) = _key(key.readAsBytesSync());
    return SimCie(
      modulus: n,
      privateExponent: d,
      certificate: cert.readAsBytesSync(),
      knowsIasByName: !nxp,
      splitDhParameters: !gemalto,
      shortEndOfFile: eof,
      lengthOnlyFirst: late,
    );
  }

  CieIdentity identity(SimCie s, {String pin = '12345678'}) => CieIdentity((job) async {
        final card = CieCard((a) async => s.transceive(a));
        await card.open();
        await card.verifyPin(pin);
        return job(card, await card.readCertificate());
      });

  for (final (name, make) in <(String, SimCie Function())>[
    ('chip comune', () => sim()),
    ('chip NXP', () => sim(nxp: true, eof: true)),
    ('prime CIE Gemalto', () => sim(gemalto: true, late: true)),
  ]) {
    test('firma un PDF valido: $name', () async {
      final pdf = File('test/dati/contratto.pdf').readAsBytesSync();
      final signed = await identity(make()).sign(pdf, reason: 'Prova');
      expect(signed.sublist(0, pdf.length), pdf, reason: 'l\'originale resta intatto');
      final signature = PdfSignature.of(PdfDocument.open(signed)).single;
      expect(signature.signerName, 'Mario Rossi');
      expect(signature.validate().intact, isTrue);
    }, skip: skip);
  }

  test('firma un PDF protetto da password', () async {
    final pdf = File('test/dati/protetto.pdf').readAsBytesSync();
    final signed = await identity(sim()).sign(pdf, password: 'segreta');
    final doc = PdfDocument.open(signed, password: 'segreta');
    expect(PdfSignature.of(doc).single.validate().intact, isTrue);
  }, skip: skip);

  test('PIN errato: conta i tentativi e poi blocca', () async {
    final s = sim();
    final seen = <String>[];
    for (var i = 0; i < 4; i++) {
      final card = CieCard((a) async => s.transceive(a));
      await card.open();
      try {
        await card.verifyPin('99999999');
      } on CieException catch (e) {
        seen.add('${e.error.name} ${e.attempts}');
      }
    }
    expect(seen, ['wrongPin 2', 'wrongPin 1', 'blocked null', 'blocked null']);
  }, skip: skip);

  test('un\'altra carta viene riconosciuta', () {
    final card = CieCard((a) async => Uint8List.fromList([0x6A, 0x82]));
    expect(card.open(), throwsA(isA<CieException>().having((e) => e.error, 'errore', CieError.notCie)));
  });
}
