/// La CIE come identità di firma per l'editor PDF.
library;

import 'dart:typed_data';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:pdf_cos/pdf_cos.dart' show X509Certificate, rsaPkcs1SignatureAlgorithm;
import 'package:pdf_document/pdf_document.dart';

import 'cie_card.dart';

/// L'utente ha chiuso la finestra della CIE prima della firma.
class CieCancelled implements Exception {
  const CieCancelled();
}

/// Firma con la carta appoggiata al telefono: riceve il certificato appena
/// letto e la carta con il PIN già verificato.
typedef CieJob = Future<Uint8List> Function(CieCard card, Uint8List certificate);

/// Il PDF resta sul telefono: alla carta arriva solo l'impronta da firmare.
class CieIdentity implements PdfDigitalSignatureIdentity {
  CieIdentity(this._withCard);

  /// Mostra la finestra della CIE ed esegue il lavoro quando la carta è
  /// pronta. Null se l'utente rinuncia.
  final Future<Uint8List?> Function(CieJob job) _withCard;

  // Nome e validità si conoscono solo dopo aver letto la carta.
  @override
  String? get signerName => null;
  @override
  DateTime get validFrom => DateTime(2016);
  @override
  DateTime get validUntil => DateTime(2100);
  @override
  int get certificateCount => 1;

  @override
  Future<Uint8List> sign(
    Uint8List bytes, {
    String password = '',
    String? fieldName,
    String? signerName,
    String? reason,
    String? location,
    String? contactInfo,
    DateTime? signingTime,
    PdfSignatureAppearance? appearance,
  }) async {
    final signed = await _withCard((card, certificate) {
      final end = X509Certificate.parse(certificate).notAfter.toLocal();
      if (end.isBefore(DateTime.now())) {
        throw FormatException('il certificato della carta è scaduto il ${end.day}/${end.month}/${end.year}');
      }
      return PdfEditor(PdfDocument.open(bytes, password: password)).saveSignedPadesRemote(
        signer: _CieSigner(card, certificate),
        fieldName: fieldName,
        signerName: cieHolderName(certificate) ?? signerName,
        reason: reason,
        location: location,
        contactInfo: contactInfo,
        signingTime: signingTime,
        appearance: appearance,
      );
    });
    return signed ?? (throw const CieCancelled());
  }
}

class _CieSigner implements PdfRemoteSigner {
  _CieSigner(this._card, this._certificate);
  final CieCard _card;
  final Uint8List _certificate;

  @override
  List<Uint8List> get certificates => [_certificate];

  @override
  Uint8List get signatureAlgorithm => rsaPkcs1SignatureAlgorithm();

  @override
  Future<Uint8List> signDigest(Uint8List digest) => _card.signSha256(digest);
}
