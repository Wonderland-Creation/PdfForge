/// Conversioni pure-Dart (nessun import Flutter): possono girare in un isolate
/// con `Isolate.run`, così l'interfaccia non si blocca sui file grandi.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:pdf_cos/pdf_cos.dart' show CosPasswordException;
import 'package:pdf_document/pdf_document.dart';

import 'doc_model.dart';
import 'doc_scan.dart';
import 'pdf_layout.dart';

// =========================================================== immagini → PDF

/// Prepara una foto per il PDF: applica la rotazione EXIF, ridimensiona il
/// lato lungo a [maxSide] px e, se [document] è vero, la trasforma in un
/// "documento scansionato" (bianco e nero ad alto contrasto).
Uint8List prepareImage(Uint8List bytes, {bool document = false, int maxSide = 2400}) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw const FormatException('Formato immagine non supportato');
  }
  var image = img.bakeOrientation(decoded);
  final longSide = image.width > image.height ? image.width : image.height;
  if (longSide > maxSide) {
    image = image.width >= image.height
        ? img.copyResize(image, width: maxSide, interpolation: img.Interpolation.average)
        : img.copyResize(image, height: maxSide, interpolation: img.Interpolation.average);
  }
  if (document) {
    // effetto scanner: toglie ombre e luce non uniforme, carta bianca
    final rgb = image.convert(format: img.Format.uint8, numChannels: 3);
    final clean = cleanDocument(Raster(rgb.width, rgb.height,
        Uint8List.fromList(rgb.getBytes(order: img.ChannelOrder.rgb))));
    image = img.grayscale(rasterToImage(clean));
  }
  return img.encodeJpg(image, quality: document ? 80 : 85);
}

/// Un'immagine → se stessa (.jpg); più immagini → .zip.
Uint8List zipJpegs(List<Uint8List> jpegs, String baseName) {
  final archive = Archive();
  final width = jpegs.length.toString().length.clamp(2, 4);
  for (var i = 0; i < jpegs.length; i++) {
    final name = '${baseName}_pagina_${(i + 1).toString().padLeft(width, '0')}.jpg';
    archive.addFile(ArchiveFile(name, jpegs[i].length, jpegs[i]));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// Un PDF A4 con una immagine (JPEG) per pagina, centrata e adattata.
Uint8List imagesToPdf(List<Uint8List> jpegs) => PdfImageDocument.fromImageBytes(
      jpegs,
      pageSize: PdfPageSize.a4,
      fit: PdfImageFit.contain,
      align: PdfImageAlign.center,
    );

// =========================================================== operazioni PDF

Uint8List blankPdf({int pages = 1}) =>
    PdfBlankDocument.create(pageSize: PdfPageSize.a4, pageCount: pages);

/// Unisce nell'ordine dato. Se il primo file è protetto, il risultato resta
/// protetto con la sua password.
Uint8List mergePdfs(List<Uint8List> pdfs, List<String> passwords) =>
    PdfMerger.merge(pdfs, passwords: passwords);

enum PdfAccess { ok, passwordNeeded, damaged }

/// Prova ad aprire il file, senza mai lanciare eccezioni.
PdfAccess probePdf(Uint8List pdf, String password) {
  try {
    final doc = PdfDocument.open(pdf, password: password);
    return doc.pageCount > 0 ? PdfAccess.ok : PdfAccess.damaged;
  } on CosPasswordException {
    return PdfAccess.passwordNeeded;
  } catch (_) {
    return PdfAccess.damaged;
  }
}

/// Copia senza protezione, per le operazioni che riscrivono tutto il file.
/// Un PDF non protetto torna com'è.
Uint8List unlockedCopy(Uint8List pdf, String password) {
  if (!PdfDocument.open(pdf, password: password).cos.isEncrypted) return pdf;
  // si parte da un documento libero e gli si aggiungono le pagine
  final merged = PdfMerger.merge([blankPdf(), pdf], passwords: ['', password]);
  final editor = PdfEditor(PdfDocument.open(merged))..removePage(0);
  return editor.save();
}

int pdfPageCount(Uint8List pdf, String password) =>
    PdfDocument.open(pdf, password: password).pageCount;

bool isSignedPdf(Uint8List pdf, String password) =>
    PdfSignature.of(PdfDocument.open(pdf, password: password)).isNotEmpty;

/// Ruota tutte le pagine di [degrees] (multiplo di 90).
Uint8List rotateAllPages(Uint8List pdf, String password, int degrees) {
  final doc = PdfDocument.open(pdf, password: password);
  final editor = PdfEditor(doc);
  for (var i = 0; i < doc.pageCount; i++) {
    editor.rotatePage(i, degrees);
  }
  return editor.save();
}

class CompressOutcome {
  const CompressOutcome(this.bytes, this.before, this.after, {this.unlocked = false});
  final Uint8List bytes;
  final int before;
  final int after;

  /// L'originale era protetto e la copia compressa non lo è più.
  final bool unlocked;
}

/// Il file ha firme digitali: comprimerlo le invaliderebbe.
class SignedPdfException implements Exception {
  const SignedPdfException();
}

/// [level]: 0 = senza perdita, 1 = bilanciata (150 dpi), 2 = forte (96 dpi).
CompressOutcome compressPdf(Uint8List pdf, String password, int level, {bool dropSignatures = false}) {
  final open = unlockedCopy(pdf, password);
  final doc = PdfDocument.open(open);
  if (!dropSignatures && PdfSignature.of(doc).isNotEmpty) throw const SignedPdfException();
  final options = PdfCompressionOptions(
    targetDpi: switch (level) { 0 => null, 1 => 150, _ => 96 },
    jpegQuality: switch (level) { 0 => 85, 1 => 75, _ => 60 },
    allowInvalidateSignatures: dropSignatures,
  );
  final result = PdfCompressor.optimize(doc, options: options);
  return CompressOutcome(result.bytes, pdf.length, result.bytes.length, unlocked: !identical(open, pdf));
}

// =========================================================== PDF → blocchi

/// Pagine che sono solo una foto: vanno passate all'OCR prima di convertire.
List<int> pagesWithoutText(Uint8List pdf, String password) =>
    scannedPages(PdfDocument.open(pdf, password: password));

DocLayout pdfLayout(Uint8List pdf, String password, {bool images = true}) =>
    pdfToLayout(PdfDocument.open(pdf, password: password), images: images);

String blocksToText(List<DocBlock> blocks) {
  final out = StringBuffer();
  DocBlock? prev;
  for (final b in blocks) {
    // le voci di uno stesso elenco restano attaccate
    if (prev != null && !(prev.kind == DocBlockKind.listItem && b.kind == DocBlockKind.listItem)) {
      out.writeln();
    }
    switch (b.kind) {
      case DocBlockKind.pageBreak:
        out.writeln('\f');
      case DocBlockKind.image:
        continue;
      case DocBlockKind.table:
        for (final row in b.cells) {
          out.writeln(row
              .map((c) => c.text.replaceAll('\n', ' ') + '\t' * (c.span - 1))
              .join('\t')
              .trimRight());
        }
      default:
        out.writeln('${'  ' * b.level}${b.textWithMarker}');
    }
    prev = b;
  }
  return out.toString().trimRight();
}

final _bullet = RegExp(r'^([ \t]*)([•\-–·▪◦*]|\(?(?:\d{1,3}(?:\.\d{1,3})*|[a-zA-Z])[.)])[ \t]+');

// =========================================================== TXT → blocchi

List<DocBlock> parseTxt(Uint8List bytes) {
  var text = utf8.decode(bytes, allowMalformed: true);
  // File salvati da Blocco note in ANSI: troppi caratteri sostitutivi → Latin-1.
  if ('�'.allMatches(text).length > 3) text = latin1.decode(bytes);
  if (text.startsWith('﻿')) text = text.substring(1);
  return textToBlocks(text);
}

/// Testo libero → blocchi. Le righe vuote separano i paragrafi, le righe
/// singole vanno a capo dentro lo stesso paragrafo. Righe che iniziano con
/// `#` diventano titoli (stile Markdown).
List<DocBlock> textToBlocks(String text) {
  final blocks = <DocBlock>[];
  for (final para in text.replaceAll('\r\n', '\n').split(RegExp(r'\n\s*\n'))) {
    final t = para.trimRight();
    if (t.trim().isEmpty) continue;
    if (t == '\f' || t.trim() == '\f') {
      blocks.add(const DocBlock.pageBreak());
      continue;
    }
    final heading = RegExp(r'^(#{1,3})\s+(.*)$', dotAll: true).firstMatch(t.trimLeft());
    if (heading != null) {
      final kind = switch (heading.group(1)!.length) {
        1 => DocBlockKind.heading1,
        2 => DocBlockKind.heading2,
        _ => DocBlockKind.heading3,
      };
      blocks.add(DocBlock(kind, runs: [DocRun(heading.group(2)!.trim())]));
    } else if (_bullet.hasMatch(t)) {
      for (final line in t.split('\n')) {
        if (line.trim().isEmpty) continue;
        final m = _bullet.firstMatch(line);
        if (m == null && blocks.last.kind == DocBlockKind.listItem) {
          // riga di seguito: appartiene alla voce sopra
          final last = blocks.removeLast();
          blocks.add(DocBlock(DocBlockKind.listItem,
              marker: last.marker,
              level: last.level,
              runs: [DocRun('${last.plainText}\n${line.trim()}')]));
          continue;
        }
        final mark = m?[2];
        blocks.add(DocBlock(DocBlockKind.listItem,
            // il numero scritto dall'utente resta quello
            marker: mark == null || RegExp(r'^[-*]$').hasMatch(mark) ? '•' : mark,
            level: ((m?[1]?.length ?? 0) ~/ 2).clamp(0, 4),
            runs: [DocRun(line.substring(m?.end ?? 0).trim())]));
      }
    } else {
      blocks.add(DocBlock.paragraph(t.replaceAll('\f', '')));
    }
  }
  return blocks;
}
