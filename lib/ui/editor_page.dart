import 'dart:typed_data';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/material.dart';

import '../services/files.dart';
import 'actions.dart';
import 'common.dart';

class EditorPage extends StatefulWidget {
  const EditorPage({super.key, required this.bytes, required this.name});

  final Uint8List bytes;
  final String name;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

enum _Menu { share, word, text, images, compress, rotate }

class _EditorPageState extends State<EditorPage> {
  late Uint8List _current = widget.bytes; // ultima versione con le modifiche
  bool _dirty = false;

  String get _base => baseNameOf(widget.name);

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

  Future<void> _menu(_Menu m) async {
    final name = widget.name;
    switch (m) {
      case _Menu.share:
        try {
          await Files.share(_current, '$_base.pdf');
        } catch (e) {
          if (mounted) toast(context, 'Errore: ${describeError(e)}');
        }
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
            PopupMenuButton<_Menu>(
              tooltip: 'Esporta e strumenti',
              onSelected: _menu,
              itemBuilder: (_) => const [
                PopupMenuItem(
                    value: _Menu.share,
                    child: ListTile(leading: Icon(Icons.share), title: Text('Condividi PDF'))),
                PopupMenuDivider(),
                PopupMenuItem(
                    value: _Menu.word,
                    child: ListTile(leading: Icon(Icons.description), title: Text('Esporta in Word'))),
                PopupMenuItem(
                    value: _Menu.text,
                    child: ListTile(leading: Icon(Icons.notes), title: Text('Esporta testo'))),
                PopupMenuItem(
                    value: _Menu.images,
                    child: ListTile(leading: Icon(Icons.image), title: Text('Esporta immagini'))),
                PopupMenuDivider(),
                PopupMenuItem(
                    value: _Menu.compress,
                    child: ListTile(leading: Icon(Icons.compress), title: Text('Comprimi'))),
                PopupMenuItem(
                    value: _Menu.rotate,
                    child: ListTile(
                        leading: Icon(Icons.rotate_90_degrees_cw), title: Text('Ruota tutte le pagine'))),
              ],
            ),
          ],
        ),
        body: PdfEditorView(
          bytes: widget.bytes,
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
        ),
      ),
    );
  }
}
