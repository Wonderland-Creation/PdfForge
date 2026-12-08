/// Conversioni pure-Dart (nessun import Flutter): possono girare in un isolate
/// con `Isolate.run`, così l'interfaccia non si blocca sui file grandi.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:pdf_document/pdf_document.dart';
import 'package:pdf_graphics/pdf_graphics.dart' show PdfTextExtractor;
import 'package:xml/xml.dart';

import 'doc_model.dart';
import 'doc_scan.dart';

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
  final List<int>? zipped = ZipEncoder().encode(archive);
  return Uint8List.fromList(zipped!);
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

Uint8List mergePdfs(List<Uint8List> pdfs) => PdfMerger.merge(pdfs);

/// Ruota tutte le pagine di [degrees] (multiplo di 90).
Uint8List rotateAllPages(Uint8List pdf, int degrees) {
  final doc = PdfDocument.open(pdf);
  final editor = PdfEditor(doc);
  for (var i = 0; i < doc.pageCount; i++) {
    editor.rotatePage(i, degrees);
  }
  return editor.save();
}

class CompressOutcome {
  const CompressOutcome(this.bytes, this.before, this.after);
  final Uint8List bytes;
  final int before;
  final int after;
}

/// [level]: 0 = senza perdita, 1 = bilanciata (150 dpi), 2 = forte (96 dpi).
CompressOutcome compressPdf(Uint8List pdf, int level) {
  final options = switch (level) {
    0 => const PdfCompressionOptions(),
    1 => const PdfCompressionOptions(targetDpi: 150, jpegQuality: 75),
    _ => const PdfCompressionOptions(targetDpi: 96, jpegQuality: 60),
  };
  final result = PdfCompressor.optimize(PdfDocument.open(pdf), options: options);
  return CompressOutcome(result.bytes, result.bytesBefore, result.bytesAfter);
}

int pdfPageCount(Uint8List pdf) => PdfDocument.open(pdf).pageCount;

// =========================================================== PDF → testo

/// Testo grezzo di ogni pagina.
List<String> extractPdfText(Uint8List pdf) {
  final doc = PdfDocument.open(pdf);
  return [
    for (var i = 0; i < doc.pageCount; i++) PdfTextExtractor.extract(doc, i).text,
  ];
}

final _sentenceEnd = RegExp(r'[.!?:;»")\]]\s*$');
final _bullet = RegExp(r'^\s*([•\-–·▪◦*]|\d{1,3}[.)])\s+');

/// Ricostruisce i paragrafi dalle righe estratte: unisce le righe spezzate
/// dall'impaginazione, ricompone le parole sillabate e separa le pagine.
List<DocBlock> pdfTextToBlocks(List<String> pages) {
  final blocks = <DocBlock>[];
  for (var p = 0; p < pages.length; p++) {
    if (p > 0) blocks.add(const DocBlock.pageBreak());
    final lines = const LineSplitter()
        .convert(pages[p])
        .map((l) => l.replaceAll(RegExp(r'\s+'), ' ').trimRight())
        .toList();
    final maxLen = lines.fold<int>(0, (m, l) => l.length > m ? l.length : m);
    final buf = StringBuffer();
    var isList = false;

    void flush() {
      final text = buf.toString().trim();
      if (text.isNotEmpty) {
        blocks.add(DocBlock(isList ? DocBlockKind.listItem : DocBlockKind.paragraph,
            runs: [DocRun(text)]));
      }
      buf.clear();
      isList = false;
    }

    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) {
        flush();
        continue;
      }
      if (_bullet.hasMatch(line)) {
        flush();
        isList = true;
        buf.write(line.replaceFirst(_bullet, ''));
      } else if (buf.isEmpty) {
        buf.write(line);
      } else {
        final current = buf.toString();
        if (current.endsWith('-') && !current.endsWith(' -')) {
          // parola sillabata a fine riga
          buf
            ..clear()
            ..write(current.substring(0, current.length - 1))
            ..write(line);
        } else {
          buf.write(' ');
          buf.write(line);
        }
      }
      // Fine paragrafo: frase chiusa su una riga corta (non piena fino al margine).
      final short = maxLen > 0 && line.length < maxLen * 0.75;
      if (short && _sentenceEnd.hasMatch(line)) flush();
    }
    flush();
  }
  return blocks;
}

String blocksToText(List<DocBlock> blocks) {
  final out = StringBuffer();
  for (final b in blocks) {
    switch (b.kind) {
      case DocBlockKind.pageBreak:
        out.writeln('\f');
      case DocBlockKind.table:
        for (final row in b.rows) {
          out.writeln(row.join('\t'));
        }
        out.writeln();
      case DocBlockKind.listItem:
        out
          ..writeln('• ${b.plainText}')
          ..writeln();
      default:
        out
          ..writeln(b.plainText)
          ..writeln();
    }
  }
  return out.toString().trimRight();
}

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
        blocks.add(DocBlock(DocBlockKind.listItem,
            runs: [DocRun(line.replaceFirst(_bullet, '').trim())]));
      }
    } else {
      blocks.add(DocBlock.paragraph(t.replaceAll('\f', '')));
    }
  }
  return blocks;
}

// =========================================================== Word (.docx) → blocchi

bool _onOff(XmlElement? e) {
  if (e == null) return false;
  final v = _attr(e, 'val');
  return v == null || !(v == '0' || v == 'false' || v == 'off' || v == 'none');
}

String? _attr(XmlElement e, String local) {
  for (final a in e.attributes) {
    if (a.name.local == local) return a.value;
  }
  return null;
}

XmlElement? _child(XmlElement e, String local) {
  for (final c in e.childElements) {
    if (c.name.local == local) return c;
  }
  return null;
}

Iterable<XmlElement> _desc(XmlElement e, String local) =>
    e.descendantElements.where((d) => d.name.local == local);

List<DocBlock> parseDocx(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  ArchiveFile? docFile;
  for (final f in archive.files) {
    if (f.name == 'word/document.xml') docFile = f;
  }
  if (docFile == null) {
    throw const FormatException('Non è un file Word (.docx) valido');
  }
  final xml = utf8.decode(List<int>.from(docFile.content as List), allowMalformed: true);
  final root = XmlDocument.parse(xml).rootElement;
  final body = _desc(root, 'body').firstOrNull;
  if (body == null) return const [];

  final blocks = <DocBlock>[];
  for (final el in body.childElements) {
    switch (el.name.local) {
      case 'p':
        blocks.addAll(_paragraph(el));
      case 'tbl':
        final rows = <List<String>>[
          for (final tr in el.childElements.where((c) => c.name.local == 'tr'))
            [
              for (final tc in tr.childElements.where((c) => c.name.local == 'tc'))
                _desc(tc, 'p').map(_plainParagraphText).where((s) => s.isNotEmpty).join('\n'),
            ],
        ];
        if (rows.isNotEmpty) blocks.add(DocBlock(DocBlockKind.table, rows: rows));
      case 'sdt':
        for (final p in _desc(el, 'p')) {
          blocks.addAll(_paragraph(p));
        }
    }
  }
  return blocks;
}

String _plainParagraphText(XmlElement p) => _runsOf(p).map((r) => r.text).join().trim();

List<DocRun> _runsOf(XmlElement p) {
  final runs = <DocRun>[];
  for (final r in _desc(p, 'r')) {
    final rPr = _child(r, 'rPr');
    final bold = _onOff(rPr == null ? null : _child(rPr, 'b'));
    final italic = _onOff(rPr == null ? null : _child(rPr, 'i'));
    final sb = StringBuffer();
    for (final c in r.childElements) {
      switch (c.name.local) {
        case 't':
          sb.write(c.innerText);
        case 'tab':
          sb.write('\t');
        case 'br':
        case 'cr':
          if (_attr(c, 'type') != 'page') sb.write('\n');
        case 'noBreakHyphen':
          sb.write('-');
      }
    }
    if (sb.isNotEmpty) runs.add(DocRun(sb.toString(), bold: bold, italic: italic));
  }
  return runs;
}

List<DocBlock> _paragraph(XmlElement p) {
  final out = <DocBlock>[];
  final hasPageBreak = _desc(p, 'br').any((b) => _attr(b, 'type') == 'page') ||
      _desc(p, 'pageBreakBefore').isNotEmpty;
  if (hasPageBreak) out.add(const DocBlock.pageBreak());

  final pPr = _child(p, 'pPr');
  final style = pPr == null ? null : _child(pPr, 'pStyle');
  final styleId = (style == null ? '' : _attr(style, 'val') ?? '').toLowerCase();
  final isList = pPr != null && _child(pPr, 'numPr') != null;

  final kind = switch (styleId) {
    'title' || 'titolo' || 'heading1' || 'titolo1' => DocBlockKind.heading1,
    'subtitle' || 'sottotitolo' || 'heading2' || 'titolo2' => DocBlockKind.heading2,
    final s when s.startsWith('heading') || s.startsWith('titolo') => DocBlockKind.heading3,
    _ when isList || styleId.contains('list') || styleId.contains('elenco') => DocBlockKind.listItem,
    _ => DocBlockKind.paragraph,
  };

  final runs = _runsOf(p);
  if (runs.isNotEmpty) out.add(DocBlock(kind, runs: runs));
  return out;
}

// =========================================================== blocchi → Word (.docx)

final _invalidXml = RegExp('[\u0000-\u0008\u000B\u000C\u000E-\u001F￾￿]');

String _esc(String s) => s
    .replaceAll(_invalidXml, '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String _runXml(DocRun r) {
  final props = StringBuffer();
  if (r.bold) props.write('<w:b/>');
  if (r.italic) props.write('<w:i/>');
  final rPr = props.isEmpty ? '' : '<w:rPr>$props</w:rPr>';
  final parts = r.text.split('\n');
  final sb = StringBuffer('<w:r>$rPr');
  for (var i = 0; i < parts.length; i++) {
    if (i > 0) sb.write('<w:br/>');
    final tabs = parts[i].split('\t');
    for (var j = 0; j < tabs.length; j++) {
      if (j > 0) sb.write('<w:tab/>');
      if (tabs[j].isNotEmpty) sb.write('<w:t xml:space="preserve">${_esc(tabs[j])}</w:t>');
    }
  }
  sb.write('</w:r>');
  return sb.toString();
}

Uint8List buildDocx(List<DocBlock> blocks, {String title = ''}) {
  final body = StringBuffer();
  for (final b in blocks) {
    switch (b.kind) {
      case DocBlockKind.pageBreak:
        body.write('<w:p><w:r><w:br w:type="page"/></w:r></w:p>');
      case DocBlockKind.table:
        body.write('<w:tbl><w:tblPr><w:tblStyle w:val="TableGrid"/><w:tblW w:w="0" w:type="auto"/>'
            '<w:tblBorders>'
            '<w:top w:val="single" w:sz="4" w:space="0" w:color="999999"/>'
            '<w:left w:val="single" w:sz="4" w:space="0" w:color="999999"/>'
            '<w:bottom w:val="single" w:sz="4" w:space="0" w:color="999999"/>'
            '<w:right w:val="single" w:sz="4" w:space="0" w:color="999999"/>'
            '<w:insideH w:val="single" w:sz="4" w:space="0" w:color="999999"/>'
            '<w:insideV w:val="single" w:sz="4" w:space="0" w:color="999999"/>'
            '</w:tblBorders></w:tblPr>');
        for (final row in b.rows) {
          body.write('<w:tr>');
          for (final cell in row) {
            body.write('<w:tc><w:p>${_runXml(DocRun(cell))}</w:p></w:tc>');
          }
          if (row.isEmpty) body.write('<w:tc><w:p/></w:tc>');
          body.write('</w:tr>');
        }
        body.write('</w:tbl><w:p/>');
      default:
        final style = switch (b.kind) {
          DocBlockKind.heading1 => 'Heading1',
          DocBlockKind.heading2 => 'Heading2',
          DocBlockKind.heading3 => 'Heading3',
          DocBlockKind.listItem => 'ListBullet',
          _ => null,
        };
        body.write('<w:p>');
        if (style != null) body.write('<w:pPr><w:pStyle w:val="$style"/></w:pPr>');
        if (b.kind == DocBlockKind.listItem) body.write(_runXml(const DocRun('•\t')));
        for (final r in b.runs) {
          body.write(_runXml(r));
        }
        body.write('</w:p>');
    }
  }

  const ns = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"';
  final document = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:document $ns><w:body>$body'
      '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/>'
      '<w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134" '
      'w:header="709" w:footer="709" w:gutter="0"/></w:sectPr>'
      '</w:body></w:document>';

  final files = <String, String>{
    '[Content_Types].xml': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
        '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
        '</Types>',
    '_rels/.rels': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>'
        '</Relationships>',
    'word/_rels/document.xml.rels': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '</Relationships>',
    'word/document.xml': document,
    'word/styles.xml': _stylesXml,
    'docProps/core.xml': '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:title>${_esc(title)}</dc:title><dc:creator>PDFForge</dc:creator>'
        '</cp:coreProperties>',
  };

  final archive = Archive();
  files.forEach((name, content) {
    final data = utf8.encode(content);
    archive.addFile(ArchiveFile(name, data.length, data));
  });
  final List<int>? zipped = ZipEncoder().encode(archive);
  return Uint8List.fromList(zipped!);
}

const _stylesXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
    '<w:docDefaults><w:rPrDefault><w:rPr>'
    '<w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Calibri" w:cs="Calibri"/>'
    '<w:sz w:val="22"/><w:szCs w:val="22"/><w:lang w:val="it-IT"/></w:rPr></w:rPrDefault>'
    '<w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault>'
    '</w:docDefaults>'
    '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>'
    '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/>'
    '<w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="360" w:after="120"/><w:outlineLvl w:val="0"/></w:pPr>'
    '<w:rPr><w:b/><w:color w:val="1F3864"/><w:sz w:val="36"/><w:szCs w:val="36"/></w:rPr></w:style>'
    '<w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/>'
    '<w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="240" w:after="80"/><w:outlineLvl w:val="1"/></w:pPr>'
    '<w:rPr><w:b/><w:color w:val="2F5496"/><w:sz w:val="28"/><w:szCs w:val="28"/></w:rPr></w:style>'
    '<w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/>'
    '<w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="200" w:after="60"/><w:outlineLvl w:val="2"/></w:pPr>'
    '<w:rPr><w:b/><w:sz w:val="24"/><w:szCs w:val="24"/></w:rPr></w:style>'
    '<w:style w:type="paragraph" w:styleId="ListBullet"><w:name w:val="List Bullet"/><w:basedOn w:val="Normal"/>'
    '<w:pPr><w:ind w:left="360" w:hanging="360"/><w:spacing w:after="60"/></w:pPr></w:style>'
    '<w:style w:type="table" w:styleId="TableGrid"><w:name w:val="Table Grid"/>'
    '<w:tblPr><w:tblCellMar><w:left w:w="108" w:type="dxa"/><w:right w:w="108" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style>'
    '</w:styles>';
