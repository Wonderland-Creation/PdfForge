/// OCR sul telefono: aggiunge uno strato di testo invisibile, selezionabile e
/// ricercabile, alle pagine scansionate.
///
/// Motore: PaddleOCR PP-OCRv5 mobile su ONNX Runtime (pacchetto
/// pdf_ocr_ondevice). Il modello (~21 MB) si scarica una sola volta, con il
/// consenso dell'utente, e viene verificato con SHA-256; poi tutto gira
/// offline. I documenti non lasciano mai il telefono.
library;

import 'dart:typed_data';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:pdf_document/pdf_document.dart';
import 'package:pdf_ocr_ondevice/pdf_ocr_ondevice.dart';

class OcrResult {
  const OcrResult(this.bytes, this.lines);
  final Uint8List bytes;

  /// Righe di testo aggiunte (0 = niente di nuovo da riconoscere).
  final int lines;
}

class Ocr {
  Ocr._();

  static final PdfOcrModel model = PdfOcrModels.ppOcrV5Mobile;

  static bool get supported => PdfOcrModelManager.isSupported;

  /// Dimensione del download in MB, dalle dimensioni dichiarate nel modello.
  static int get downloadMb {
    var total = 0;
    for (final f in model.files) {
      total += f.sizeBytes ?? 0;
    }
    return total == 0 ? 21 : (total / (1024 * 1024)).ceil();
  }

  static Future<bool> isReady() async {
    if (!supported) return false;
    final manager = PdfOcrModelManager();
    try {
      return await manager.isDownloaded(model);
    } finally {
      manager.close();
    }
  }

  /// Scarica il modello. [onProgress] riceve la percentuale (0–100) o null
  /// se la dimensione non è nota.
  static Future<void> download({void Function(int? percent)? onProgress}) async {
    final manager = PdfOcrModelManager();
    try {
      await manager.download(
        model,
        onProgress: (p) {
          final total = p.totalBytes;
          onProgress?.call(total > 0 ? (p.receivedBytes * 100 ~/ total).clamp(0, 100) : null);
        },
      );
    } finally {
      manager.close();
    }
  }

  /// Esegue l'OCR su tutte le pagine. Il testo già presente non viene
  /// duplicato. Gira nell'isolate principale (serve il renderer), mentre
  /// l'inferenza va in un isolate dedicato.
  static Future<OcrResult> run(
    Uint8List pdf, {
    String password = '',
    void Function(int page, int total)? onPage,
  }) async {
    final manager = PdfOcrModelManager();
    OnDeviceOcrEngine? engine;
    try {
      engine = await OnDeviceOcrEngine.fromDownloadedModel(manager, model);
      final editor = PdfEditor(PdfDocument.open(pdf, password: password));
      final total = editor.document.pageCount;
      var lines = 0;
      for (var i = 0; i < total; i++) {
        onPage?.call(i, total);
        lines += await editor.applyOcr(
          i,
          engine,
          pixelRatio: OnDeviceOcrEngine.pixelRatioFor(editor.document.page(i)),
        );
      }
      onPage?.call(total, total);
      return OcrResult(lines == 0 ? pdf : editor.save(), lines);
    } finally {
      await engine?.dispose();
      manager.close();
    }
  }
}
