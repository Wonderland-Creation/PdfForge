/// Flussi delle conversioni e degli strumenti, condivisi tra home ed editor.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';

import '../services/converters.dart';
import '../services/doc_model.dart';
import '../services/docx.dart';
import '../services/files.dart';
import '../services/ocr.dart';
import '../services/pdf_writer.dart';
import '../services/render.dart';
import 'common.dart';

String baseNameOf(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 ? name : name.substring(0, i);
}

/// Il PDF su cui lavorare: quello già aperto nell'editor oppure uno scelto
/// ora dal telefono, con la password se serve.
Future<PickedFile?> _source(BuildContext context, PickedFile? open) async {
  if (open != null) return open;
  try {
    final f = await Files.pickPdf();
    if (f == null || !context.mounted) return null;
    return await unlockPdf(context, f);
  } catch (e) {
    if (context.mounted) toast(context, 'Impossibile aprire il file: ${describeError(e)}');
    return null;
  }
}

// ------------------------------------------------------------------ apertura

Future<void> openPdfFromDevice(BuildContext context) async {
  final f = await _source(context, null);
  if (f != null && context.mounted) await openEditor(context, f);
}

/// Sceglie un PDF e lo apre direttamente sulla firma digitale.
Future<void> signPdfFromDevice(BuildContext context) async {
  final f = await _source(context, null);
  if (f != null && context.mounted) await openEditor(context, f, sign: true);
}

Future<void> newBlankPdf(BuildContext context) async {
  final bytes = await runTask(context, 'Creo il PDF…', (_) => compute(_blank, null));
  if (bytes != null && context.mounted) {
    await openEditor(context, PickedFile('Nuovo documento.pdf', bytes));
  }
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
    if (file.extension == 'docx') {
      final layout = await compute(parseDocx, file.bytes);
      if (layout.blocks.isEmpty) throw const FormatException('Il documento è vuoto');
      return layoutToPdf(layout, title: file.baseName);
    }
    final blocks = await compute(parseTxt, file.bytes);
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

/// Se [file] è null fa scegliere un PDF dal telefono.
Future<void> pdfToWord(BuildContext context, {PickedFile? file}) =>
    _pdfToTextual(context, file, word: true);

Future<void> pdfToText(BuildContext context, {PickedFile? file}) =>
    _pdfToTextual(context, file, word: false);

Future<void> _pdfToTextual(BuildContext context, PickedFile? open, {required bool word}) async {
  final f = await _source(context, open);
  if (f == null || !context.mounted) return;
  var source = f.bytes;

  // Pagine scansionate: senza OCR in Word restano immagini e nel testo mancano.
  final scans = await compute(_scans, (f.bytes, f.password));
  if (!context.mounted) return;
  if (scans.pages.isNotEmpty) {
    final all = scans.pages.length == scans.total;
    final which = all
        ? 'Questo PDF è una scansione, senza testo.'
        : scans.pages.length == 1
            ? 'La pagina ${scans.pages.first + 1} è una scansione, senza testo.'
            : 'Le pagine ${_ranges(scans.pages)} sono scansioni, senza testo.';
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Riconoscere il testo?'),
        content: Text('$which Con l\'OCR il testo viene letto e convertito; senza OCR '
            '${word ? 'in Word restano come immagini' : 'quelle pagine vengono saltate'}.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          if (word || !all)
            TextButton(
                onPressed: () => Navigator.pop(ctx, false), child: const Text('Senza OCR')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Usa l\'OCR')),
        ],
      ),
    );
    if (choice == null || !context.mounted) return;
    if (choice) {
      final ocr = await _ocrBytes(context, f);
      if (ocr == null || !context.mounted) return;
      source = ocr.bytes;
    }
  }
  final input = source;
  final out = await runTask(context, word ? 'Converto in Word…' : 'Estraggo il testo…',
      (_) => compute(_pdfTextual, (input, f.password, f.baseName, word)));
  if (out != null && context.mounted) {
    await showResult(context, bytes: out, fileName: word ? '${f.baseName}.docx' : '${f.baseName}.txt');
  }
}

/// [0, 1, 2, 5] → "1-3, 6".
String _ranges(List<int> pages) {
  final out = <String>[];
  for (var i = 0; i < pages.length;) {
    var j = i;
    while (j + 1 < pages.length && pages[j + 1] == pages[j] + 1) {
      j++;
    }
    out.add(j == i ? '${pages[i] + 1}' : '${pages[i] + 1}-${pages[j] + 1}');
    i = j + 1;
  }
  return out.join(', ');
}

Future<void> pdfToImagesFlow(BuildContext context, {PickedFile? file}) async {
  final f = await _source(context, file);
  if (f == null || !context.mounted) return;
  final result = await runTask(context, 'Preparo le immagini…', (setLabel) {
    return pdfToImages(f.bytes, f.baseName,
        password: f.password,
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

Future<void> compressFlow(BuildContext context, {PickedFile? file}) async {
  final f = await _source(context, file);
  if (f == null || !context.mounted) return;
  if (await compute(_isSigned, (f.bytes, f.password))) {
    if (!context.mounted ||
        !await confirm(
            context,
            'PDF firmato digitalmente',
            'Comprimere riscrive tutto il file: nella copia compressa la firma digitale non sarà '
                'più valida. L\'originale non viene toccato.',
            'Comprimi lo stesso')) {
      return;
    }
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
  final out = await runTask(
      context, 'Comprimo…', (_) => compute(_compress, (f.bytes, f.password, level)));
  if (out != null && context.mounted) {
    final saved = out.before == 0 ? 0 : ((out.before - out.after) * 100 / out.before).round();
    final size = saved <= 0
        ? 'Già ottimizzato: nessuna riduzione possibile'
        : '${formatSize(out.before)} → ${formatSize(out.after)} (−$saved%)';
    await showResult(context,
        bytes: out.bytes,
        fileName: '${f.baseName}_compresso.pdf',
        detail: out.unlocked ? '$size · copia senza password' : size);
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

Future<void> rotateFlow(BuildContext context, {PickedFile? file}) async {
  final f = await _source(context, file);
  if (f == null || !context.mounted) return;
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
  final out = await runTask(
      context, 'Ruoto le pagine…', (_) => compute(_rotate, (f.bytes, f.password, degrees)));
  if (out != null && context.mounted) {
    await showResult(context,
        bytes: out, fileName: '${f.baseName}_ruotato.pdf', password: f.password);
  }
}

// ------------------------------------------------------------------ OCR

/// Si assicura che il modello OCR sia sul telefono, chiedendo il permesso di
/// scaricarlo la prima volta. True se è pronto.
Future<bool> ensureOcrModel(BuildContext context) async {
  if (!Ocr.supported) {
    toast(context, 'OCR non disponibile su questo dispositivo');
    return false;
  }
  if (await Ocr.isReady()) return true;
  if (!context.mounted) return false;
  final go = await confirm(
    context,
    'Scaricare il modello OCR?',
    'Per riconoscere il testo serve scaricare una sola volta il modello OCR '
        '(circa ${Ocr.downloadMb} MB, meglio con il Wi-Fi).\n\n'
        'Dopo funziona senza Internet. I tuoi documenti restano sempre sul telefono: '
        'non viene inviato nulla.',
    'Scarica',
  );
  if (!go || !context.mounted) return false;
  final ok = await runTask(context, 'Scarico il modello OCR…', (setLabel) async {
    await Ocr.download(
      onProgress: (pct) =>
          setLabel(pct == null ? 'Scarico il modello OCR…' : 'Scarico il modello OCR… $pct%'),
    );
    return true;
  });
  return ok == true;
}

/// OCR su [file] con avanzamento. Null se annullato o fallito.
Future<OcrResult?> _ocrBytes(BuildContext context, PickedFile file) async {
  if (!await ensureOcrModel(context) || !context.mounted) return null;
  return runTask(context, 'Riconosco il testo…', (setLabel) {
    return Ocr.run(file.bytes,
        password: file.password,
        onPage: (i, n) => setLabel(i < n ? 'Riconosco il testo… pagina ${i + 1} di $n' : 'Salvo…'));
  });
}

/// Rende ricercabile un PDF scansionato. Se [file] è null lo fa scegliere.
Future<void> ocrFlow(BuildContext context, {PickedFile? file}) async {
  final f = await _source(context, file);
  if (f == null || !context.mounted) return;
  final result = await _ocrBytes(context, f);
  if (result == null || !context.mounted) return;
  if (result.lines == 0) {
    toast(context, 'Nessun testo nuovo da riconoscere: il PDF è già ricercabile o non contiene scritte');
    return;
  }
  await showResult(context,
      bytes: result.bytes,
      fileName: '${f.baseName}_ocr.pdf',
      password: f.password,
      detail: '${result.lines} righe riconosciute · ${formatSize(result.bytes.length)}');
}

// ------------------------------------------------------------------ isolate
// Funzioni top-level: compute() le esegue in un isolate senza trascinarsi
// dietro BuildContext o altri oggetti non trasferibili.

Uint8List _blank(void _) => blankPdf();

({List<int> pages, int total}) _scans((Uint8List, String) a) =>
    (pages: pagesWithoutText(a.$1, a.$2), total: pdfPageCount(a.$1, a.$2));

bool _isSigned((Uint8List, String) a) => isSignedPdf(a.$1, a.$2);

Uint8List _docx((List<DocBlock>, String) a) => buildDocx(DocLayout(a.$1), title: a.$2);

Uint8List _pdfTextual((Uint8List, String, String, bool) a) {
  final (source, password, base, word) = a;
  final layout = pdfLayout(source, password, images: word);
  if (layout.blocks.every((b) => b.isEmpty || b.kind == DocBlockKind.pageBreak)) {
    throw const FormatException('Nel PDF non c\'è nulla da convertire');
  }
  return word
      ? buildDocx(layout, title: base)
      : Uint8List.fromList(utf8.encode(blocksToText(layout.blocks)));
}

CompressOutcome _compress((Uint8List, String, int) a) =>
    compressPdf(a.$1, a.$2, a.$3, dropSignatures: true);

Uint8List _rotate((Uint8List, String, int) a) => rotateAllPages(a.$1, a.$2, a.$3);
