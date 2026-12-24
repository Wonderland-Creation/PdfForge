/// Modello minimo di documento a blocchi, usato come formato intermedio per
/// tutte le conversioni (Word/TXT/PDF ↔ testo, Word, PDF).
library;

import 'dart:typed_data';

class DocRun {
  const DocRun(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.size,
    this.color,
    this.font,
  });

  final String text;
  final bool bold;
  final bool italic;
  final bool underline;
  final bool strike;

  /// Corpo in punti. Null = quello predefinito del blocco.
  final double? size;

  /// Colore 0xRRGGBB. Null = nero.
  final int? color;

  /// Famiglia (solo verso Word). Null = quella predefinita.
  final String? font;

  DocRun withText(String t) => DocRun(t,
      bold: bold,
      italic: italic,
      underline: underline,
      strike: strike,
      size: size,
      color: color,
      font: font);

  bool sameStyle(DocRun o) =>
      bold == o.bold &&
      italic == o.italic &&
      underline == o.underline &&
      strike == o.strike &&
      size == o.size &&
      color == o.color &&
      font == o.font;
}

enum DocBlockKind { heading1, heading2, heading3, paragraph, listItem, table, image, pageBreak }

enum DocAlign { left, center, right, justify }

/// Immagine pronta da incorporare (JPEG o PNG), con la misura sulla pagina.
class DocImage {
  const DocImage(this.bytes, this.extension, this.width, this.height);
  final Uint8List bytes;

  /// `jpg` o `png`.
  final String extension;

  /// Misure in punti.
  final double width;
  final double height;
}

/// Cella di tabella: uno o più paragrafi.
class DocCell {
  const DocCell(this.blocks, {this.span = 1, this.continued = false});

  DocCell.text(String text)
      : blocks = [if (text.isNotEmpty) DocBlock.paragraph(text)],
        span = 1,
        continued = false;

  final List<DocBlock> blocks;

  /// Colonne occupate.
  final int span;

  /// Prosegue la cella della riga sopra (unione verticale).
  final bool continued;

  String get text => blocks
      .where((b) => b.kind != DocBlockKind.image)
      .map((b) => b.kind == DocBlockKind.table
          ? b.cells.map((r) => r.map((c) => c.text).join(' ')).join('\n')
          : b.textWithMarker)
      .where((t) => t.trim().isNotEmpty)
      .join('\n');
}

class DocBlock {
  const DocBlock(
    this.kind, {
    this.runs = const [],
    this.cells = const [],
    this.widths = const [],
    this.marker,
    this.level = 0,
    this.align = DocAlign.left,
    this.image,
    this.borders = true,
  });

  DocBlock.paragraph(String text) : this(DocBlockKind.paragraph, runs: [DocRun(text)]);

  const DocBlock.pageBreak() : this(DocBlockKind.pageBreak);

  final DocBlockKind kind;
  final List<DocRun> runs;

  /// Solo per [DocBlockKind.table].
  final List<List<DocCell>> cells;

  /// Larghezze relative delle colonne (facoltative).
  final List<double> widths;

  /// Solo per [DocBlockKind.table]: disegna i bordi.
  final bool borders;

  /// Solo per [DocBlockKind.listItem]: il segno esatto dell'originale
  /// («1.», «2.3», «a)», «•»). Null = pallino.
  final String? marker;

  /// Livello di rientro dell'elenco (0 = primo).
  final int level;

  final DocAlign align;
  final DocImage? image;

  String get plainText => runs.map((r) => r.text).join();

  String get textWithMarker =>
      kind == DocBlockKind.listItem ? '${marker ?? '•'} $plainText' : plainText;

  bool get isEmpty => switch (kind) {
        DocBlockKind.pageBreak || DocBlockKind.table || DocBlockKind.image => false,
        _ => plainText.trim().isEmpty,
      };
}

/// Un documento con il suo formato di pagina (punti).
class DocLayout {
  const DocLayout(
    this.blocks, {
    this.pageWidth = 595.28,
    this.pageHeight = 841.89,
    this.marginLeft = 56.7,
    this.marginRight = 56.7,
    this.marginTop = 56.7,
    this.marginBottom = 56.7,
    this.header = const [],
    this.footer = const [],
  });

  final List<DocBlock> blocks;
  final double pageWidth, pageHeight;
  final double marginLeft, marginRight, marginTop, marginBottom;
  final List<DocBlock> header, footer;

  double get contentWidth => pageWidth - marginLeft - marginRight;
}

/// Segnaposto del numero di pagina e del totale nelle intestazioni.
const pageNumberMark = '\uE000';
const pageCountMark = '\uE001';
