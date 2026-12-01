import 'dart:typed_data';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:pdf_document/pdf_document.dart';
import 'package:flutter/material.dart';

import '../services/files.dart';
import 'actions.dart';
import 'common.dart';
import 'sign_dialog.dart';

class EditorPage extends StatefulWidget {
  const EditorPage({super.key, required this.bytes, required this.name, this.signOnOpen = false});

  final Uint8List bytes;
  final String name;

  /// Apre subito la firma digitale (dalla home, "Firma digitale").
  final bool signOnOpen;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

enum _Menu { share, sign, ocr, word, text, images, compress, rotate }

class _EditorPageState extends State<EditorPage> {
  // Sessione di modifica gestita da noi: serve per firmare digitalmente
  // (la firma diventa una nuova revisione, annullabile).
  late final PdfEditingController _session = PdfEditingController(widget.bytes);
  late Uint8List _current = widget.bytes; // ultima versione con le modifiche
  bool _dirty = false;
  bool _signing = false;

  String get _base => baseNameOf(widget.name);

  @override
  void initState() {
    super.initState();
    if (widget.signOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _digitallySign();
      });
    }
  }

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }

  Future<bool> _save(Uint8List bytes, String fileName) async {
    try {
      final ok = await Files.save(bytes, fileName);
      if (ok && mounted) toast(context, 'Salvato: $fileName');
      return ok;
    } catch (e) {
      if (mounted) toast(context, 'Errore nel salvataggio: ${describeError(e)}');
      return false;
    }
  }

  Future<void> _onSave(Uint8List bytes) async {
    _current = bytes;
    if (await _save(bytes, '$_base.pdf') && mounted) setState(() => _dirty = false);
  }

  Future<void> _onSaveAs(Uint8List bytes) async {
    _current = bytes;
    if (await _save(bytes, '${_base}_modificato.pdf') && mounted) {
      setState(() => _dirty = false);
    }
  }

  Future<void> _onSplit(List<Uint8List> parts) async {
    var saved = 0;
    for (var i = 0; i < parts.length; i++) {
      if (await _save(parts[i], '${_base}_parte${i + 1}.pdf')) saved++;
    }
    if (mounted) toast(context, 'Salvate $saved di ${parts.length} parti');
  }

  Future<Uint8List?> _pickPdfToInsert() async {
    try {
      return (await Files.pickOne(['pdf']))?.bytes;
    } catch (e) {
      if (mounted) toast(context, 'Impossibile leggere il file: ${describeError(e)}');
      return null;
    }
  }

  // ---------------------------------------------------------------- firma

  /// Riquadro predefinito in basso a destra dell'ultima pagina, per chi
  /// firma dal menu invece di disegnare il riquadro con lo strumento.
  PdfRect _defaultBox(int page) {
    final box = _session.document.page(page).cropBox;
    const boxW = 220.0, boxH = 70.0, margin = 36.0;
    return PdfRect(box.right - margin - boxW, box.bottom + margin, box.right - margin,
        box.bottom + margin + boxH);
  }

  /// Chiamato dallo strumento "riquadro firma" dell'editor (pageRect in
  /// coordinate PDF) oppure dal menu.
  Future<void> _digitallySign({int? pageIndex, PdfRect? pageRect}) async {
    if (_signing) return;
    final options = await showSignDialog(context);
    if (options == null || !mounted) return;
    setState(() => _signing = true);
    try {
      final page = pageIndex ?? _session.document.pageCount - 1;
      final ok = await _session.addDigitalSignature(
        options.identity,
        signerName: options.identity.signerName,
        reason: options.reason,
        location: options.location,
        signingTime: DateTime.now(),
        appearance: italianAppearance(page, pageRect ?? _defaultBox(page)),
      );
      if (!ok || !mounted) return;
      _current = _session.bytes;
      setState(() => _dirty = true);
      // Il PDF firmato va salvato subito, con un nome che lo distingue.
      if (await _save(_current, '${_base}_firmato.pdf') && mounted) {
        setState(() => _dirty = false);
        _warnAfterSigning();
      }
    } on FormatException catch (e) {
      if (mounted) toast(context, 'Firma non riuscita: ${e.message}');
    } catch (e) {
      if (mounted) toast(context, 'Firma non riuscita: ${describeError(e)}');
    } finally {
      if (mounted) setState(() => _signing = false);
    }
  }

  void _warnAfterSigning() {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        duration: const Duration(seconds: 8),
        content: const Text(
            'Documento firmato. Modifiche successive restano valide come nuove revisioni, '
            'ma la firma copre solo la versione firmata.'),
        action: SnackBarAction(
          label: 'Annulla firma',
          onPressed: () {
            if (!_session.canUndo) return;
            _session.undo();
            _current = _session.bytes;
            setState(() => _dirty = true);
          },
        ),
      ));
  }

  // ---------------------------------------------------------------- menu

  Future<void> _menu(_Menu m) async {
    final name = widget.name;
    switch (m) {
      case _Menu.share:
        try {
          await Files.share(_current, '$_base.pdf');
        } catch (e) {
          if (mounted) toast(context, 'Errore: ${describeError(e)}');
        }
      case _Menu.sign:
        await _digitallySign();
      case _Menu.ocr:
        await ocrFlow(context, pdf: _current, name: name);
      case _Menu.word:
        await pdfToWord(context, pdf: _current, name: name);
      case _Menu.text:
        await pdfToText(context, pdf: _current, name: name);
      case _Menu.images:
        await pdfToImagesFlow(context, pdf: _current, name: name);
      case _Menu.compress:
        await compressFlow(context, pdf: _current, name: name);
      case _Menu.rotate:
        await rotateFlow(context, pdf: _current, name: name);
    }
  }

  Future<void> _close() async {
    if (_dirty) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Modifiche non salvate'),
          content: const Text('Chiudere il PDF senza salvare?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Chiudi senza salvare'),
            ),
          ],
        ),
      );
      if (discard != true) return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  static PopupMenuItem<_Menu> _item(_Menu value, IconData icon, String label) => PopupMenuItem(
        value: value,
        child: ListTile(leading: Icon(icon), title: Text(label)),
      );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Chiudi PDF',
            onPressed: _close,
          ),
          title: Text(_dirty ? '• ${widget.name}' : widget.name, overflow: TextOverflow.ellipsis),
          actions: [
            if (_signing)
              const Padding(
                padding: EdgeInsets.all(16),
                child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
              ),
            PopupMenuButton<_Menu>(
              tooltip: 'Esporta e strumenti',
              onSelected: _menu,
              itemBuilder: (_) => [
                _item(_Menu.share, Icons.share, 'Condividi PDF'),
                const PopupMenuDivider(),
                _item(_Menu.sign, Icons.verified_user, 'Firma digitale'),
                _item(_Menu.ocr, Icons.document_scanner, 'Riconosci testo (OCR)'),
                const PopupMenuDivider(),
                _item(_Menu.word, Icons.description, 'Esporta in Word'),
                _item(_Menu.text, Icons.notes, 'Esporta testo'),
                _item(_Menu.images, Icons.image, 'Esporta immagini'),
                const PopupMenuDivider(),
                _item(_Menu.compress, Icons.compress, 'Comprimi'),
                _item(_Menu.rotate, Icons.rotate_90_degrees_cw, 'Ruota tutte le pagine'),
              ],
            ),
          ],
        ),
        body: PdfEditorView(
          controller: _session,
          documentId: '${widget.name}#${widget.bytes.length}',
          onDocumentChanged: (bytes) {
            _current = bytes;
            if (!_dirty) setState(() => _dirty = true);
          },
          onSave: _onSave,
          onSaveAs: _onSaveAs,
          onExportPages: (bytes) => _save(bytes, '${_base}_estratto.pdf'),
          onSplitPages: _onSplit,
          onPickPdfToInsert: _pickPdfToInsert,
          // Attiva lo strumento "riquadro firma": si disegna il riquadro sulla
          // pagina e poi si sceglie il certificato.
          onPlaceSignature: (context, {required pageIndex, required pageRect}) =>
              _digitallySign(pageIndex: pageIndex, pageRect: pageRect),
        ),
      ),
    );
  }
}
