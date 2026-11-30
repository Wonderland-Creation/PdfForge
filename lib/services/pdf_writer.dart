/// Impaginazione di testo in PDF (A4, margini 2 cm) con il pacchetto `pdf`.
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart' as pdfl;
import 'package:pdf/widgets.dart' as pw;

import 'doc_model.dart';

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

/// Crea un PDF dai [blocks]. Gira in un isolate separato.
Future<Uint8List> blocksToPdf(List<DocBlock> blocks, {String title = ''}) async {
  final fonts = await _loadFonts();
  return compute(_buildArgs, (blocks, title, fonts));
}

Future<Uint8List> _buildArgs((List<DocBlock>, String, _FontBytes?) a) =>
    _build(a.$1, a.$2, a.$3);

Future<Uint8List> _build(List<DocBlock> blocks, String title, _FontBytes? f) async {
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

  final doc = pw.Document(title: title.isEmpty ? null : title, creator: 'PDFForge');
  doc.addPage(
    pw.MultiPage(
      pageFormat: pdfl.PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(2 * pdfl.PdfPageFormat.cm),
      theme: theme.copyWith(
        defaultTextStyle: theme.defaultTextStyle.copyWith(fontSize: 11, lineSpacing: 2),
      ),
      maxPages: 2000,
      footer: (ctx) => ctx.pagesCount < 2
          ? pw.SizedBox()
          : pw.Align(
              alignment: pw.Alignment.centerRight,
              child: pw.Text('${ctx.pageNumber} / ${ctx.pagesCount}',
                  style: const pw.TextStyle(fontSize: 8, color: pdfl.PdfColors.grey600)),
            ),
      build: (ctx) => [
        if (title.trim().isNotEmpty)
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 14),
            child: pw.Text(title.trim(),
                style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold)),
          ),
        for (final b in blocks)
          for (final part in _splitLong(b)) ..._widgets(part),
      ],
    ),
  );
  return doc.save();
}

const _maxChunk = 1200;

/// Un singolo blocco di testo più alto di una pagina manderebbe in errore
/// l'impaginazione: i paragrafi lunghi vengono divisi in pezzi più piccoli,
/// tagliando su spazi, che una volta impaginati si leggono di seguito.
List<DocBlock> _splitLong(DocBlock b) {
  if (b.kind == DocBlockKind.table || b.kind == DocBlockKind.pageBreak) return [b];
  if (b.plainText.length <= _maxChunk) return [b];
  final out = <DocBlock>[];
  var current = <DocRun>[];
  var len = 0;
  void push() {
    if (current.isNotEmpty) {
      final kind = out.isEmpty ? b.kind : DocBlockKind.paragraph;
      out.add(DocBlock(kind, runs: current));
    }
    current = <DocRun>[];
    len = 0;
  }

  for (final r in b.runs) {
    var text = r.text;
    while (len + text.length > _maxChunk) {
      final room = _maxChunk - len;
      var cut = text.lastIndexOf(RegExp(r'\s'), room.clamp(0, text.length - 1));
      if (cut <= 0) cut = room.clamp(1, text.length);
      current.add(DocRun(text.substring(0, cut), bold: r.bold, italic: r.italic));
      push();
      text = text.substring(cut).trimLeft();
    }
    if (text.isNotEmpty) {
      current.add(DocRun(text, bold: r.bold, italic: r.italic));
      len += text.length;
    }
  }
  push();
  return out;
}

List<pw.Widget> _widgets(DocBlock b) {
  switch (b.kind) {
    case DocBlockKind.pageBreak:
      return [pw.NewPage()];
    case DocBlockKind.table:
      if (b.rows.isEmpty) return const [];
      final cols = b.rows.fold<int>(0, (m, r) => r.length > m ? r.length : m);
      return [
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 8),
          child: pw.Table(
            border: pw.TableBorder.all(color: pdfl.PdfColors.grey500, width: 0.5),
            children: [
              for (final row in b.rows)
                pw.TableRow(children: [
                  for (var i = 0; i < cols; i++)
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(4),
                      child: pw.Text(i < row.length ? row[i] : '',
                          style: const pw.TextStyle(fontSize: 9.5)),
                    ),
                ]),
            ],
          ),
        ),
      ];
    default:
      if (b.isEmpty) return const [];
      final size = switch (b.kind) {
        DocBlockKind.heading1 => 18.0,
        DocBlockKind.heading2 => 15.0,
        DocBlockKind.heading3 => 13.0,
        _ => 11.0,
      };
      final heading = b.kind == DocBlockKind.heading1 ||
          b.kind == DocBlockKind.heading2 ||
          b.kind == DocBlockKind.heading3;
      final text = pw.RichText(
        text: pw.TextSpan(
          style: pw.TextStyle(
            fontSize: size,
            fontWeight: heading ? pw.FontWeight.bold : null,
          ),
          children: [
            for (final r in b.runs)
              pw.TextSpan(
                text: r.text,
                style: pw.TextStyle(
                  fontWeight: r.bold ? pw.FontWeight.bold : null,
                  fontStyle: r.italic ? pw.FontStyle.italic : null,
                ),
              ),
          ],
        ),
      );
      final child = b.kind == DocBlockKind.listItem
          ? pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.SizedBox(width: 14, child: pw.Text('•')),
                pw.Expanded(child: text),
              ],
            )
          : text;
      return [
        pw.Padding(
          padding: pw.EdgeInsets.only(top: heading ? 10 : 0, bottom: heading ? 4 : 6),
          child: child,
        ),
      ];
  }
}
