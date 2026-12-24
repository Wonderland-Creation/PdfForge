// Conversioni: niente testo, tabelle, elenchi, immagini o pagine persi.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdf_document/pdf_document.dart';
import 'package:pdfforge/services/converters.dart';
import 'package:pdfforge/services/doc_model.dart';
import 'package:pdfforge/services/docx.dart';
import 'package:pdfforge/services/layout_pdf.dart';

Uint8List _file(String name) => File('test/dati/$name').readAsBytesSync();

Iterable<DocBlock> _of(DocLayout d, DocBlockKind k) => d.blocks.where((b) => b.kind == k);

void _contratto(DocLayout d) {
  final text = blocksToText(d.blocks);
  expect(text, contains('1. Oggetto del contratto'));
  expect(text, contains('2. Scaricare la pressione e attendere che il manometro segni zero prima di '
      'allentare qualunque raccordo della linea di mandata'));
  expect(text, contains('• guarnizioni'));
  expect(text, contains('Pompa 2\tA-1207\t4980\tsostituire tenuta e verificare allineamento'));
  expect(text, contains('102\tCuscinetto SKF\t18,50'));
  expect(_of(d, DocBlockKind.table).length, 2);
  expect(_of(d, DocBlockKind.image).length, 2);
}

void main() {
  test('PDF → contenuto', () => _contratto(pdfLayout(_file('contratto.pdf'), '')));

  test('PDF → Word → contenuto', () {
    _contratto(parseDocx(buildDocx(pdfLayout(_file('contratto.pdf'), ''))));
  });

  test('Word → PDF → contenuto', () async {
    final word = parseDocx(_file('rapporto.docx'));
    expect(word.header, isNotEmpty);
    expect(word.footer, isNotEmpty);
    final pdf = await buildLayoutPdf(word, pw.ThemeData.base());
    expect(pdfPageCount(pdf, ''), 2);
    final text = blocksToText(pdfLayout(pdf, '').blocks);
    expect(text, contains('2. Scaricata la pressione'));
    expect(text, contains('Cuscinetto 6205\tSKF\t18,50'));
    expect('NOTA IMPORTANTE'.allMatches(text).length, 1, reason: 'casella di testo una volta sola');
    expect(text, contains('Pagina 1 di 2'));
  });

  test('due colonne si leggono una dopo l\'altra', () {
    expect(_of(pdfLayout(_file('colonne.pdf'), ''), DocBlockKind.table), isEmpty);
  });

  test('le pagine scansionate si riconoscono e restano come immagini', () {
    final pdf = _file('misto.pdf');
    final scans = pagesWithoutText(pdf, '');
    expect(scans, isNotEmpty);
    expect(scans.length, lessThan(pdfPageCount(pdf, '')));
    expect(_of(pdfLayout(pdf, ''), DocBlockKind.image), isNotEmpty);
  });

  test('PDF con password', () {
    final pdf = _file('protetto.pdf');
    expect(probePdf(pdf, ''), PdfAccess.passwordNeeded);
    expect(probePdf(pdf, 'sbagliata'), PdfAccess.passwordNeeded);
    expect(probePdf(pdf, 'segreta'), PdfAccess.ok);
    expect(probePdf(Uint8List.fromList([1, 2, 3]), ''), PdfAccess.damaged);
    expect(probePdf(rotateAllPages(pdf, 'segreta', 90), ''), PdfAccess.passwordNeeded);
    final small = compressPdf(pdf, 'segreta', 1);
    expect(small.unlocked, isTrue);
    expect(PdfDocument.open(small.bytes).pageCount, pdfPageCount(pdf, 'segreta'));
    final merged = mergePdfs([_file('contratto.pdf'), pdf], ['', 'segreta']);
    expect(pdfPageCount(merged, ''), pdfPageCount(pdf, 'segreta') + 2);
  });

  test('un paragrafo o una riga di tabella più lunghi di una pagina non bloccano', () async {
    final long = List.filled(1500, 'parola').join(' ');
    final pdf = await buildLayoutPdf(
        DocLayout([
          DocBlock(DocBlockKind.paragraph, runs: [DocRun(long)]),
          DocBlock(DocBlockKind.table, cells: [
            [DocCell.text(long), DocCell.text('fine')]
          ]),
        ]),
        pw.ThemeData.base());
    final text = blocksToText(pdfLayout(pdf, '').blocks);
    expect('parola'.allMatches(text).length, 3000);
    expect(text, contains('fine'));
  });
}
