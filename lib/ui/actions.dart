/// Flussi delle conversioni e degli strumenti, condivisi tra home ed editor.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';

import '../services/converters.dart';
import '../services/doc_model.dart';
import '../services/files.dart';
import '../services/ocr.dart';
import '../services/pdf_writer.dart';
import '../services/render.dart';
import 'common.dart';

String baseNameOf(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 ? name : name.substring(0, i);
}

Future<PickedFile?> _pickPdf(BuildContext context) async {
  try {
    return await Files.pickOne(['pdf']);
  } catch (e) {
    if (context.mounted) toast(context, 'Impossibile aprire il file: ${describeError(e)}');
    return null;
  }
}

// ------------------------------------------------------------------ apertura

Future<void> openPdfFromDevice(BuildContext context) async {
  final f = await _pickPdf(context);
  if (f != null && context.mounted) openEditor(context, f.bytes, f.name);
}

/// Sceglie un PDF e lo apre direttamente sulla firma digitale.
Future<void> signPdfFromDevice(BuildContext context) async {
  final f = await _pickPdf(context);
  if (f != null && context.mounted) openEditor(context, f.bytes, f.name, sign: true);
}

Future<void> newBlankPdf(BuildContext context) async {
  final bytes = await runTask(context, 'Creo il PDF…', (_) => compute(_blank, null));
  if (bytes != null && context.mounted) openEditor(context, bytes, 'Nuovo documento.pdf');
}

// ------------------------------------------------------------------ → PDF

Future<void> officeToPdf(BuildContext context) async {
  PickedFile? f;
  try {
    f = await Files.pickOne(['docx', 'txt', 'md']);
  } catch (e) {
    if (context.mounted) toast(context, 'Impossibile aprire il file: ${describeError(e)}');
  }
  if (f == null || !context.mounted) return;
  final file = f;
  final pdf = await runTask(context, 'Converto ${file.name}…', (_) async {
    final bytes = file.bytes;
    final blocks = file.extension == 'docx'
        ? await compute(parseDocx, bytes)
        : await compute(parseTxt, bytes);
    if (blocks.isEmpty) throw const FormatException('Il documento è vuoto');
    return blocksToPdf(blocks);
  });
  if (pdf != null && context.mounted) {
    await showResult(context, bytes: pdf, fileName: '${file.baseName}.pdf');
  }
}

Future<void> textToPdf(BuildContext context, String title, String text) async {
  final pdf = await runTask(context, 'Creo il PDF…', (_) async {
    final blocks = textToBlocks(text);
    if (blocks.isEmpty && title.trim().isEmpty) {
      throw const FormatException('Scrivi qualcosa prima');
    }
    return blocksToPdf(blocks, title: title);
  });
  if (pdf != null && context.mounted) {
    final name = title.trim().isEmpty ? 'Documento' : _safeName(title);
    await showResult(context, bytes: pdf, fileName: '$name.pdf');
  }
}

Future<void> textToDocx(BuildContext context, String title, String text) async {
  final docx = await runTask(context, 'Creo il file Word…', (_) async {
    final blocks = [
      if (title.trim().isNotEmpty) DocBlock(DocBlockKind.heading1, runs: [DocRun(title.trim())]),
      ...textToBlocks(text),
    ];
    if (blocks.isEmpty) throw const FormatException('Scrivi qualcosa prima');
    return compute(_docx, (blocks, title));
  });
  if (docx != null && context.mounted) {
    final name = title.trim().isEmpty ? 'Documento' : _safeName(title);
    await showResult(context, bytes: docx, fileName: '$name.docx');
  }
}

String _safeName(String s) {
  final clean = s.trim().replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]'), '_');
  return clean.length > 60 ? clean.substring(0, 60) : clean;
}

// ------------------------------------------------------------------ PDF →

/// Se [pdf] è null fa scegliere un PDF dal telefono.
Future<void> pdfToWord(BuildContext context, {Uint8List? pdf, String? name}) =>
    _pdfToTextual(context, pdf: pdf, name: name, word: true);

Future<void> pdfToText(BuildContext context, {Uint8List? pdf, String? name}) =>
    _pdfToTextual(context, pdf: pdf, name: name, word: false);

Future<void> _pdfToTextual(BuildContext context,
    {Uint8List? pdf, String? name, required bool word}) async {
  var bytes = pdf;
  var fileName = name ?? 'documento.pdf';
  if (bytes == null) {
    final f = await _pickPdf(context);
    if (f == null) return;
    bytes = f.bytes;
    fileName = f.name;
  }
  if (!context.mounted) return;
  var source = bytes;
  final base = baseNameOf(fileName);

  // PDF scansionato (solo immagini): propone l'OCR prima di convertire.
  final hasText = await compute(_hasText, source);
  if (!hasText) {
    if (!context.mounted) return;
    final go = await _confirm(
      context,
      'PDF scansionato',
      'Questo PDF contiene solo immagini, senza testo. Vuoi riconoscere il testo '
          'con l\'OCR e poi convertirlo?',
      'Riconosci e converti',
    );
    if (go != true || !context.mounted) return;
    final ocr = await _ocrBytes(context, source);
    if (ocr == null || !context.mounted) return;
    source = ocr.bytes;
  }
  if (!context.mounted) return;
  final input = source;
  final out = await runTask(context, word ? 'Converto in Word…' : 'Estraggo il testo…',
      (_) => compute(_pdfTextual, (input, base, word)));
  if (out != null && context.mounted) {
    await showResult(context,
        bytes: out,
        fileName: word ? '$base.docx' : '$base.txt',
        detail: word
            ? '${formatSize(out.length)} · solo testo, impaginazione non conservata'
            : formatSize(out.length));
  }
}

Future<void> pdfToImagesFlow(BuildContext context, {Uint8List? pdf, String? name}) async {
  var bytes = pdf;
  var fileName = name ?? 'documento.pdf';
  if (bytes == null) {
    final f = await _pickPdf(context);
    if (f == null) return;
    bytes = f.bytes;
    fileName = f.name;
  }
  if (!context.mounted) return;
  final source = bytes;
  final result = await runTask(context, 'Preparo le immagini…', (setLabel) {
    return pdfToImages(source, baseNameOf(fileName),
        onProgress: (done, total) => setLabel('Pagina ${done < total ? done + 1 : total} di $total…'));
  });
  if (result != null && context.mounted) {
    await showResult(context,
        bytes: result.bytes,
        fileName: result.fileName,
        detail: '${result.pages} ${result.pages == 1 ? 'pagina' : 'pagine'} · '
            '${formatSize(result.bytes.length)}');
  }
}

// ------------------------------------------------------------------ strumenti

Future<void> compressFlow(BuildContext context, {Uint8List? pdf, String? name}) async {
  var bytes = pdf;
  var fileName = name ?? 'documento.pdf';
  if (bytes == null) {
    final f = await _pickPdf(context);
    if (f == null) return;
    bytes = f.bytes;
    fileName = f.name;
  }
  if (!context.mounted) return;
  final level = await showDialog<int>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Livello di compressione'),
      children: [
        _option(ctx, 0, 'Senza perdita', 'Qualità identica, riduzione minore'),
        _option(ctx, 1, 'Bilanciata', 'Immagini a 150 dpi, ottima per lo schermo'),
        _option(ctx, 2, 'Forte', 'Immagini a 96 dpi, file il più piccolo possibile'),
      ],
    ),
  );
  if (level == null || !context.mounted) return;
  final source = bytes;
  final out = await runTask(
      context, 'Comprimo…', (_) => compute(_compress, (source, level)));
  if (out != null && context.mounted) {
    final saved = out.before == 0 ? 0 : ((out.before - out.after) * 100 / out.before).round();
    await showResult(context,
        bytes: out.bytes,
        fileName: '${baseNameOf(fileName)}_compresso.pdf',
        detail: saved <= 0
            ? 'Già ottimizzato: nessuna riduzione possibile'
            : '${formatSize(out.before)} → ${formatSize(out.after)} (−$saved%)');
  }
}

Widget _option(BuildContext ctx, int value, String title, String subtitle) => SimpleDialogOption(
      onPressed: () => Navigator.pop(ctx, value),
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: Text(subtitle),
      ),
    );

Future<void> rotateFlow(BuildContext context, {Uint8List? pdf, String? name}) async {
  var bytes = pdf;
  var fileName = name ?? 'documento.pdf';
  if (bytes == null) {
    final f = await _pickPdf(context);
    if (f == null) return;
    bytes = f.bytes;
    fileName = f.name;
  }
  if (!context.mounted) return;
  final degrees = await showDialog<int>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Ruota tutte le pagine'),
      children: [
        _option(ctx, 90, '90° a destra', 'Senso orario'),
        _option(ctx, 270, '90° a sinistra', 'Senso antiorario'),
        _option(ctx, 180, '180°', 'Capovolgi'),
      ],
    ),
  );
  if (degrees == null || !context.mounted) return;
  final source = bytes;
  final out = await runTask(
      context, 'Ruoto le pagine…', (_) => compute(_rotate, (source, degrees)));
  if (out != null && context.mounted) {
    await showResult(context, bytes: out, fileName: '${baseNameOf(fileName)}_ruotato.pdf');
  }
}

// ------------------------------------------------------------------ OCR

Future<bool?> _confirm(BuildContext context, String title, String body, String ok) =>
    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
        ],
      ),
    );

/// Si assicura che il modello OCR sia sul telefono, chiedendo il permesso di
/// scaricarlo la prima volta. True se è pronto.
Future<bool> ensureOcrModel(BuildContext context) async {
  if (!Ocr.supported) {
    toast(context, 'OCR non disponibile su questo dispositivo');
    return false;
  }
  if (await Ocr.isReady()) return true;
  if (!context.mounted) return false;
  final go = await _confirm(
    context,
    'Scaricare il modello OCR?',
    'Per riconoscere il testo serve scaricare una sola volta il modello OCR '
        '(circa ${Ocr.downloadMb} MB, meglio con il Wi-Fi).\n\n'
        'Dopo funziona senza Internet. I tuoi documenti restano sempre sul telefono: '
        'non viene inviato nulla.',
    'Scarica',
  );
  if (go != true || !context.mounted) return false;
  final ok = await runTask(context, 'Scarico il modello OCR…', (setLabel) async {
    await Ocr.download(
      onProgress: (pct) =>
          setLabel(pct == null ? 'Scarico il modello OCR…' : 'Scarico il modello OCR… $pct%'),
    );
    return true;
  });
  return ok == true;
}

/// OCR su [pdf] con avanzamento. Null se annullato o fallito.
Future<OcrResult?> _ocrBytes(BuildContext context, Uint8List pdf) async {
  if (!await ensureOcrModel(context) || !context.mounted) return null;
  return runTask(context, 'Riconosco il testo…', (setLabel) {
    return Ocr.run(pdf,
        onPage: (i, n) => setLabel(i < n ? 'Riconosco il testo… pagina ${i + 1} di $n' : 'Salvo…'));
  });
}

/// Rende ricercabile un PDF scansionato. Se [pdf] è null lo fa scegliere.
Future<void> ocrFlow(BuildContext context, {Uint8List? pdf, String? name}) async {
  var bytes = pdf;
  var fileName = name ?? 'documento.pdf';
  if (bytes == null) {
    final f = await _pickPdf(context);
    if (f == null) return;
    bytes = f.bytes;
    fileName = f.name;
  }
  if (!context.mounted) return;
  final result = await _ocrBytes(context, bytes);
  if (result == null || !context.mounted) return;
  if (result.lines == 0) {
    toast(context, 'Nessun testo nuovo da riconoscere: il PDF è già ricercabile o non contiene scritte');
    return;
  }
  await showResult(context,
      bytes: result.bytes,
      fileName: '${baseNameOf(fileName)}_ocr.pdf',
      detail: '${result.lines} righe riconosciute · ${formatSize(result.bytes.length)}');
}

// ------------------------------------------------------------------ isolate
// Funzioni top-level: compute() le esegue in un isolate senza trascinarsi
// dietro BuildContext o altri oggetti non trasferibili.

Uint8List _blank(void _) => blankPdf();

bool _hasText(Uint8List pdf) => extractPdfText(pdf).any((p) => p.trim().isNotEmpty);

Uint8List _docx((List<DocBlock>, String) a) => buildDocx(a.$1, title: a.$2);

Uint8List _pdfTextual((Uint8List, String, bool) a) {
  final (source, base, word) = a;
  final pages = extractPdfText(source);
  if (pages.every((p) => p.trim().isEmpty)) {
    throw const FormatException(
        'Il PDF non contiene testo selezionabile (probabilmente è una scansione)');
  }
  final blocks = pdfTextToBlocks(pages);
  return word
      ? buildDocx(blocks, title: base)
      : Uint8List.fromList(utf8.encode(blocksToText(blocks)));
}

CompressOutcome _compress((Uint8List, int) a) => compressPdf(a.$1, a.$2);

Uint8List _rotate((Uint8List, int) a) => rotateAllPages(a.$1, a.$2);
