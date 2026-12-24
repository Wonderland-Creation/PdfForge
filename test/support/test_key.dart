import 'dart:io';

import 'package:pointycastle/asn1.dart';

/// Modulo ed esponente privato della chiave di prova test/fixtures/cie.key.
(BigInt, BigInt) testKey() {
  final outer =
      ASN1Parser(File('test/fixtures/cie.key').readAsBytesSync()).nextObject() as ASN1Sequence;
  final inner = ASN1Parser((outer.elements![2] as ASN1OctetString).octets!).nextObject();
  final n = (inner as ASN1Sequence).elements!;
  return ((n[1] as ASN1Integer).integer!, (n[3] as ASN1Integer).integer!);
}
