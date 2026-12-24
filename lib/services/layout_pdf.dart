/// Blocchi → PDF con il pacchetto `pdf`. Dart puro: gira in un isolate.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart' as pdfl;
import 'package:pdf/widgets.dart' as pw;

import 'doc_model.dart';

/// Impagina [doc]. Una tabella con una riga più alta della pagina non si può
/// spezzare: in quel caso il contenuto viene steso come testo, senza perderlo.
Future<Uint8List> buildLayoutPdf(DocLayout doc, pw.ThemeData theme,
    {String title = '', bool pageNumbers = false}) async {
  try {
    return await _LayoutWriter(doc, theme, title, pageNumbers, false).build();
  } catch (_) {
    if (!doc.blocks.any((b) => b.kind == DocBlockKind.table)) rethrow;
    return _LayoutWriter(doc, theme, title, pageNumbers, true).build();
  }
}

const _maxChunk = 1200;

/// Un singolo blocco di testo più alto di una pagina manderebbe in errore
/// l'impaginazione: i paragrafi lunghi vengono divisi in pezzi più piccoli,
/// tagliando su spazi, che una volta impaginati si leggono di seguito.
List<DocBlock> _splitLong(DocBlock b) {
  if (b.kind == DocBlockKind.table || b.kind == DocBlockKind.pageBreak || b.kind == DocBlockKind.image) {
    return [b];
  }
  if (b.plainText.length <= _maxChunk) return [b];
  final out = <DocBlock>[];
  var current = <DocRun>[];
  var len = 0;
  void push() {
    if (current.isNotEmpty) {
      out.add(out.isEmpty
          ? DocBlock(b.kind, runs: current, marker: b.marker, level: b.level, align: b.align)
          : DocBlock(DocBlockKind.paragraph, runs: current, align: b.align));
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
      current.add(r.withText(text.substring(0, cut)));
      push();
      text = text.substring(cut).trimLeft();
    }
    if (text.isNotEmpty) {
      current.add(r.withText(text));
      len += text.length;
    }
  }
  push();
  return out;
}

class _LayoutWriter {
  _LayoutWriter(this.doc, this.theme, this.title, this.pageNumbers, this.flatTables);
  final DocLayout doc;
  final pw.ThemeData theme;
  final String title;
  final bool pageNumbers;
  final bool flatTables;

  late final double _maxImage = doc.pageHeight - doc.marginTop - doc.marginBottom - 40;

  Future<Uint8List> build() {
    final out = pw.Document(title: title.isEmpty ? null : title, creator: 'PDFForge');
    out.addPage(
      pw.MultiPage(
        pageFormat: pdfl.PdfPageFormat(doc.pageWidth, doc.pageHeight),
        margin: pw.EdgeInsets.fromLTRB(
            doc.marginLeft,
            // l'intestazione sta dentro il margine superiore, se c'è posto
            doc.header.isEmpty ? doc.marginTop : math.min(doc.marginTop, 36),
            doc.marginRight,
            doc.footer.isEmpty ? doc.marginBottom : math.min(doc.marginBottom, 30)),
        theme: theme.copyWith(
          defaultTextStyle: theme.defaultTextStyle.copyWith(fontSize: 11, lineSpacing: 2),
        ),
        maxPages: 2000,
        header: doc.header.isEmpty ? null : (c) => _band(doc.header, c, bottom: 10),
        footer: (c) {
          if (doc.footer.isNotEmpty) return _band(doc.footer, c, top: 8);
          if (!pageNumbers || c.pagesCount < 2) return pw.SizedBox();
          return pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text('${c.pageNumber} / ${c.pagesCount}',
                style: const pw.TextStyle(fontSize: 8, color: pdfl.PdfColors.grey600)),
          );
        },
        build: (_) => [
          if (title.trim().isNotEmpty && pageNumbers)
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 14),
              child: pw.Text(title.trim(),
                  style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold)),
            ),
          ..._flow(doc.blocks, doc.contentWidth),
        ],
      ),
    );
    return out.save();
  }

  pw.Widget _band(List<DocBlock> blocks, pw.Context c, {double top = 0, double bottom = 0}) {
    DocBlock fill(DocBlock b) => DocBlock(b.kind,
        runs: [
          for (final r in b.runs)
            r.withText(r.text
                .replaceAll(pageNumberMark, '${c.pageNumber}')
                .replaceAll(pageCountMark, '${c.pagesCount}'))
        ],
        cells: [
          for (final row in b.cells)
            [
              for (final cell in row)
                DocCell([for (final x in cell.blocks) fill(x)], span: cell.span, continued: cell.continued)
            ]
        ],
        widths: b.widths,
        marker: b.marker,
        level: b.level,
        align: b.align,
        image: b.image,
        borders: b.borders);
    return pw.Padding(
      padding: pw.EdgeInsets.only(top: top, bottom: bottom),
      child: pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: _flow([for (final b in blocks) fill(b)], doc.contentWidth, inCell: true),
      ),
    );
  }

  List<pw.Widget> _flow(List<DocBlock> blocks, double width, {bool inCell = false}) => [
        for (final b in blocks)
          for (final part in inCell ? [b] : _splitLong(b)) ..._widgets(part, width, inCell),
      ];

  static pw.TextAlign _align(DocAlign a) => switch (a) {
        DocAlign.center => pw.TextAlign.center,
        DocAlign.right => pw.TextAlign.right,
        DocAlign.justify => pw.TextAlign.justify,
        _ => pw.TextAlign.left,
      };

  List<pw.Widget> _widgets(DocBlock b, double width, bool inCell) {
    switch (b.kind) {
      case DocBlockKind.pageBreak:
        return inCell ? const [] : [pw.NewPage()];
      case DocBlockKind.image:
        final im = b.image;
        if (im == null) return const [];
        final k = math.min(1.0, math.min(width / im.width, _maxImage / im.height));
        return [
          pw.Padding(
            padding: pw.EdgeInsets.only(bottom: inCell ? 2 : 6),
            child: pw.Align(
              alignment: switch (b.align) {
                DocAlign.center => pw.Alignment.center,
                DocAlign.right => pw.Alignment.centerRight,
                _ => pw.Alignment.centerLeft,
              },
              child: pw.Image(pw.MemoryImage(im.bytes),
                  width: im.width * k, height: im.height * k, fit: pw.BoxFit.fill),
            ),
          ),
        ];
      case DocBlockKind.table:
        if (flatTables) {
          return [
            for (final row in b.cells)
              for (final cell in row) ..._flow(cell.blocks, width),
          ];
        }
        return _table(b, width);
      default:
        if (b.isEmpty) return inCell ? const [] : [pw.SizedBox(height: 6)];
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
          textAlign: _align(b.align),
          text: pw.TextSpan(
            style: pw.TextStyle(fontSize: size, fontWeight: heading ? pw.FontWeight.bold : null),
            children: [
              for (final r in b.runs)
                pw.TextSpan(
                  text: r.text.replaceAll('\t', '    '),
                  style: pw.TextStyle(
                    fontSize: r.size,
                    color: r.color == null ? null : pdfl.PdfColor.fromInt(0xFF000000 | r.color!),
                    fontWeight: r.bold ? pw.FontWeight.bold : null,
                    fontStyle: r.italic ? pw.FontStyle.italic : null,
                    decoration: r.underline && r.strike
                        ? pw.TextDecoration.combine([pw.TextDecoration.underline, pw.TextDecoration.lineThrough])
                        : r.underline
                            ? pw.TextDecoration.underline
                            : r.strike
                                ? pw.TextDecoration.lineThrough
                                : null,
                  ),
                ),
            ],
          ),
        );
        final marker = b.marker ?? '•';
        final fs = b.runs.isEmpty ? 11.0 : b.runs.first.size ?? 11.0;
        final child = b.kind == DocBlockKind.listItem
            ? pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.SizedBox(width: 18.0 * b.level),
                  pw.SizedBox(
                      width: math.max(14, marker.length * fs * .56 + 5),
                      child: pw.Text(marker, style: pw.TextStyle(fontSize: fs))),
                  pw.Expanded(child: text),
                ],
              )
            : b.align == DocAlign.left
                ? text
                : pw.SizedBox(width: double.infinity, child: text);
        return [
          pw.Padding(
            padding: pw.EdgeInsets.only(
                top: heading && !inCell ? 8 : 0, bottom: inCell ? 1 : (heading ? 4 : 6)),
            child: child,
          ),
        ];
    }
  }

  /// Il pacchetto non sa unire le celle: le righe con celle unite diventano
  /// tabelle di una riga, con le stesse misure, accostate alle altre.
  List<pw.Widget> _table(DocBlock t, double width) {
    if (t.cells.isEmpty) return const [];
    final cols = t.cells.map((r) => r.fold<int>(0, (s, c) => s + c.span)).reduce(math.max);
    final rel = t.widths.length == cols ? t.widths : List.filled(cols, 1.0);
    final sum = rel.fold<double>(0, (a, b) => a + b);
    final w = [for (final r in rel) r / sum * width];
    final border =
        t.borders ? pw.TableBorder.all(color: pdfl.PdfColors.grey600, width: 0.5) : null;

    pw.Widget make(List<List<DocCell>> rows) {
      final widths = <int, pw.TableColumnWidth>{};
      final real = <double>[];
      var c = 0;
      for (final cell in rows.first) {
        final v = w.skip(c).take(cell.span).fold<double>(0, (a, b) => a + b);
        widths[real.length] = pw.FixedColumnWidth(v);
        real.add(v);
        c += cell.span;
      }
      for (; c < cols; c++) {
        widths[real.length] = pw.FixedColumnWidth(w[c]);
        real.add(w[c]);
      }
      return pw.Table(
        border: border,
        columnWidths: widths,
        children: [
          for (final row in rows)
            pw.TableRow(children: [
              for (var i = 0; i < real.length; i++)
                pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                  child: pw.Column(
                    mainAxisSize: pw.MainAxisSize.min,
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: i < row.length ? _flow(row[i].blocks, real[i] - 8, inCell: true) : const [],
                  ),
                ),
            ]),
        ],
      );
    }

    final out = <pw.Widget>[];
    var plain = <List<DocCell>>[];
    void flush() {
      if (plain.isNotEmpty) out.add(make(plain));
      plain = [];
    }

    for (final row in t.cells) {
      if (row.every((c) => c.span == 1) && row.length == cols) {
        plain.add(row);
      } else {
        flush();
        out.add(make([row]));
      }
    }
    flush();
    return [...out, pw.SizedBox(height: 8)];
  }
}
