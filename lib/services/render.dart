/// PDF → immagini (usa il renderer di dart_pdf_editor, quindi gira
/// nell'isolate principale: serve dart:ui).
library;

import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/foundation.dart' show compute;

class RenderedImages {
  const RenderedImages(this.bytes, this.fileName, this.pages);
  final Uint8List bytes;
  final String fileName;
  final int pages;
}

/// Una pagina → un .jpg; più pagine → un .zip con un .jpg per pagina.
Future<RenderedImages> pdfToImages(
  Uint8List pdf,
  String baseName, {
  String password = '',
  double dpi = 150,
  void Function(int done, int total)? onProgress,
}) async {
  final doc = PdfDocument.open(pdf, password: password);
  final total = doc.pageCount;
  final pages = <Uint8List>[];
  for (var i = 0; i < total; i++) {
    onProgress?.call(i, total);
    pages.add(await PdfPageExport.exportPage(
      doc.page(i),
      format: PdfRasterFormat.jpeg,
      dpi: dpi,
      jpegQuality: 88,
    ));
  }
  onProgress?.call(total, total);

  if (total == 1) return RenderedImages(pages.first, '$baseName.jpg', 1);

  final width = total.toString().length.clamp(2, 4);
  final zip = await compute(_zipPages, (pages, baseName, width));
  return RenderedImages(zip, '${baseName}_immagini.zip', total);
}

Uint8List _zipPages((List<Uint8List>, String, int) a) {
  final (pages, baseName, width) = a;
  final archive = Archive();
  for (var i = 0; i < pages.length; i++) {
    final name = '${baseName}_pagina_${(i + 1).toString().padLeft(width, '0')}.jpg';
    archive.addFile(ArchiveFile(name, pages[i].length, pages[i]));
  }
  final List<int>? z = ZipEncoder().encode(archive);
  return Uint8List.fromList(z!);
}
