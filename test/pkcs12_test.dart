// Test della firma digitale con certificati .p12 veri, generati con OpenSSL
// dalla pipeline di GitHub Actions (vedi .github/workflows/build.yml).
//
// Per ogni formato: apre il file, costruisce l'identità di firma, firma un
// PDF e verifica crittograficamente la firma prodotta.

import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_document/pdf_document.dart';
import 'package:pdfforge/services/converters.dart' show blankPdf;
import 'package:pdfforge/services/pkcs12.dart';

const _signer = 'Mario Rossi PDFForge';

Uint8List? _fixture(String name) {
  final f = File('test/fixtures/$name');
  return f.existsSync() ? f.readAsBytesSync() : null;
}

void main() {
  final cases = <(String, String, String)>[
    ('modern.p12', 'Prova123!', 'OpenSSL 3: PBES2 AES-256 + MAC SHA-256, con catena CA'),
    ('legacy.p12', 'Prova123!', 'legacy: 3DES + RC2-40 + MAC SHA-1'),
    ('nopass.p12', '', 'senza password'),
    ('aes128_sha1.p12', 'àèé ü', 'AES-128 + MAC SHA-1, password con accenti'),
  ];

  for (final (file, password, label) in cases) {
    test('$file ($label): apre, firma e verifica', () async {
      final bytes = _fixture(file);
      if (bytes == null) {
        markTestSkipped('$file non generato');
        return;
      }
      final contents = parsePkcs12(bytes, password);
      expect(contents.privateKeys, isNotEmpty);
      expect(contents.certificates, isNotEmpty);

      final identity = PdfDigitalSignatureIdentity.fromFiles(
        privateKey: contents.privateKeys.first,
        certificates: contents.certificates,
      );
      expect(identity.signerName, _signer);

      final signed = await identity.sign(
        blankPdf(),
        signerName: identity.signerName,
        reason: 'Test automatico',
        location: 'Brescia',
        appearance: const PdfSignatureAppearance(
          page: 0,
          rect: PdfRect(300, 40, 520, 110),
          signedByLabel: 'Firmato digitalmente da',
        ),
      );
      final signatures = PdfSignature.of(PdfDocument.open(signed));
      expect(signatures, hasLength(1));
      final v = signatures.first.validate();
      expect(v.digestMatches, isTrue, reason: 'impronta del documento');
      expect(v.signatureValid, isTrue, reason: 'firma RSA');
      expect(v.coversWholeDocument, isTrue);
    });
  }

  test('password errata → errore chiaro', () {
    final bytes = _fixture('modern.p12');
    if (bytes == null) {
      markTestSkipped('modern.p12 non generato');
      return;
    }
    expect(
      () => parsePkcs12(bytes, 'sbagliata'),
      throwsA(isA<Pkcs12Exception>().having((e) => e.code, 'code', Pkcs12Error.wrongPassword)),
    );
  });

  test('file che non è un .p12 → errore chiaro', () {
    expect(
      () => parsePkcs12(Uint8List.fromList('ciao'.codeUnits), 'x'),
      throwsA(isA<Pkcs12Exception>().having((e) => e.code, 'code', Pkcs12Error.notPkcs12)),
    );
  });
}
