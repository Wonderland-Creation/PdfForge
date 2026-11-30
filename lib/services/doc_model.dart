/// Modello minimo di documento a blocchi, usato come formato intermedio per
/// tutte le conversioni testuali (Word/TXT/PDF ↔ testo).
library;

class DocRun {
  const DocRun(this.text, {this.bold = false, this.italic = false});

  final String text;
  final bool bold;
  final bool italic;
}

enum DocBlockKind { heading1, heading2, heading3, paragraph, listItem, table, pageBreak }

class DocBlock {
  const DocBlock(this.kind, {this.runs = const [], this.rows = const []});

  DocBlock.paragraph(String text)
      : kind = DocBlockKind.paragraph,
        runs = [DocRun(text)],
        rows = const [];

  const DocBlock.pageBreak()
      : kind = DocBlockKind.pageBreak,
        runs = const [],
        rows = const [];

  final DocBlockKind kind;
  final List<DocRun> runs;

  /// Solo per [DocBlockKind.table]: righe → celle (testo semplice).
  final List<List<String>> rows;

  String get plainText => runs.map((r) => r.text).join();

  bool get isEmpty =>
      kind != DocBlockKind.pageBreak && kind != DocBlockKind.table && plainText.trim().isEmpty;
}
