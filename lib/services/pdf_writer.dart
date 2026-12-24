/// Impaginazione di testo in PDF (A4, margini 2 cm) con il pacchetto `pdf`.
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/widgets.dart' as pw;

import 'doc_model.dart';
import 'layout_pdf.dart';

const _fontDir = 'packages/dart_pdf_editor_assets/assets/fonts';

/// Byte dei font da incorporare. Null = usa Helvetica (solo Latin-1).
class _FontBytes {
  _FontBytes(this.regular, this.bold, this.italic, this.boldItalic, this.fallback);
  final ByteData regular, bold, italic, boldItalic;
  final ByteData? fallback;
}

_FontBytes? _cached;

Future<_FontBytes?> _loadFonts() async {
  if (_cached != null) return _cached;
  try {
    final faces = await Future.wait([
      rootBundle.load('$_fontDir/Carlito-Regular.ttf'),
      rootBundle.load('$_fontDir/Carlito-Bold.ttf'),
      rootBundle.load('$_fontDir/Carlito-Italic.ttf'),
      rootBundle.load('$_fontDir/Carlito-BoldItalic.ttf'),
    ]);
    ByteData? fallback;
    try {
      fallback = await rootBundle.load('$_fontDir/DejaVuSans.ttf');
    } catch (_) {}
    return _cached = _FontBytes(faces[0], faces[1], faces[2], faces[3], fallback);
  } catch (_) {
    return null;
  }
}

/// Crea un PDF dal documento. Gira in un isolate separato.
Future<Uint8List> layoutToPdf(DocLayout doc, {String title = '', bool pageNumbers = false}) async {
  final fonts = await _loadFonts();
  return compute(_buildArgs, (doc, title, pageNumbers, fonts));
}

/// Testo scritto nell'app o file .txt: A4 con numeri di pagina.
Future<Uint8List> blocksToPdf(List<DocBlock> blocks, {String title = ''}) =>
    layoutToPdf(DocLayout(blocks), title: title, pageNumbers: true);

Future<Uint8List> _buildArgs((DocLayout, String, bool, _FontBytes?) a) async {
  final (doc, title, numbers, f) = a;
  final theme = f == null
      ? pw.ThemeData.withFont(
          base: pw.Font.helvetica(),
          bold: pw.Font.helveticaBold(),
          italic: pw.Font.helveticaOblique(),
          boldItalic: pw.Font.helveticaBoldOblique(),
        )
      : pw.ThemeData.withFont(
          base: pw.Font.ttf(f.regular),
          bold: pw.Font.ttf(f.bold),
          italic: pw.Font.ttf(f.italic),
          boldItalic: pw.Font.ttf(f.boldItalic),
          fontFallback: [if (f.fallback != null) pw.Font.ttf(f.fallback!)],
        );
  return buildLayoutPdf(doc, theme, title: title, pageNumbers: numbers);
}
