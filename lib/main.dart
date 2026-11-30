import 'dart:typed_data';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:dart_pdf_editor_assets/dart_pdf_editor_assets.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  registerBundledEditorAssets();
  runApp(const PdfForgeApp());
}

class PdfForgeApp extends StatelessWidget {
  const PdfForgeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PDFForge',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.indigo),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: Colors.indigo,
        brightness: Brightness.dark,
      ),
      home: const HomePage(),
    );
  }
}

/// Documento aperto nell'editor.
class _OpenDoc {
  _OpenDoc(this.bytes, this.name) : id = DateTime.now().microsecondsSinceEpoch;

  final Uint8List bytes;
  final String name;
  final int id; // forza un editor nuovo a ogni apertura

  /// Nome senza estensione, per costruire i nomi dei file salvati.
  String get baseName =>
      name.toLowerCase().endsWith('.pdf') ? name.substring(0, name.length - 4) : name;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  _OpenDoc? _doc;
  bool _dirty = false; // modifiche non ancora salvate
  bool _busy = false;

  // ---------------------------------------------------------------- file I/O

  Future<PlatformFile?> _pickPdfFile() => FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['pdf'],
      );

  Future<void> _openPdf() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final file = await _pickPdfFile();
      if (file == null) return; // annullato
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      setState(() {
        _doc = _OpenDoc(bytes, file.name);
        _dirty = false;
      });
    } catch (e) {
      _toast('Impossibile aprire il file: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Per "inserisci pagine da un altro PDF" dentro l'editor.
  Future<Uint8List?> _pickPdfToInsert() async {
    try {
      final file = await _pickPdfFile();
      return file == null ? null : await file.readAsBytes();
    } catch (e) {
      _toast('Impossibile leggere il file: $e');
      return null;
    }
  }

  /// Salva [bytes] tramite il selettore di sistema. Ritorna true se salvato.
  Future<bool> _save(Uint8List bytes, String fileName) async {
    try {
      final uri = await FilePicker.saveFile(
        fileName: fileName,
        bytes: bytes,
        mimeType: 'application/pdf',
        dialogTitle: 'Salva PDF',
      );
      if (uri == null) return false; // annullato
      _toast('Salvato: $fileName');
      return true;
    } catch (e) {
      _toast('Errore nel salvataggio: $e');
      return false;
    }
  }

  Future<void> _saveDocument(Uint8List bytes) async {
    final doc = _doc;
    if (doc == null) return;
    if (await _save(bytes, '${doc.baseName}.pdf') && mounted) {
      setState(() => _dirty = false);
    }
  }

  Future<void> _saveDocumentAs(Uint8List bytes) async {
    final doc = _doc;
    if (doc == null) return;
    if (await _save(bytes, '${doc.baseName}_modificato.pdf') && mounted) {
      setState(() => _dirty = false);
    }
  }

  Future<void> _exportPages(Uint8List bytes) async {
    final doc = _doc;
    if (doc == null) return;
    await _save(bytes, '${doc.baseName}_estratto.pdf');
  }

  Future<void> _splitPages(List<Uint8List> parts) async {
    final doc = _doc;
    if (doc == null) return;
    var saved = 0;
    for (var i = 0; i < parts.length; i++) {
      if (await _save(parts[i], '${doc.baseName}_parte${i + 1}.pdf')) saved++;
    }
    _toast('Salvate $saved di ${parts.length} parti');
  }

  // ---------------------------------------------------------------- chiusura

  /// Chiude il documento, chiedendo conferma se ci sono modifiche non salvate.
  Future<void> _closeDocument() async {
    if (_dirty) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Modifiche non salvate'),
          content: const Text('Chiudere il PDF senza salvare?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annulla'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Chiudi senza salvare'),
            ),
          ],
        ),
      );
      if (discard != true) return;
    }
    if (!mounted) return;
    setState(() {
      _doc = null;
      _dirty = false;
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final doc = _doc;
    if (doc != null) return _buildEditor(doc);
    return _buildHome();
  }

  Widget _buildEditor(_OpenDoc doc) {
    // Il tasto indietro di Android chiude il PDF invece di uscire dall'app.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _closeDocument();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Chiudi PDF',
            onPressed: _closeDocument,
          ),
          title: Text(
            _dirty ? '• ${doc.name}' : doc.name,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: PdfEditorView(
          key: ValueKey(doc.id),
          bytes: doc.bytes,
          documentId: '${doc.name}#${doc.id}',
          onDocumentChanged: (_) {
            if (!_dirty) setState(() => _dirty = true);
          },
          onSave: _saveDocument,
          onSaveAs: _saveDocumentAs,
          onExportPages: _exportPages,
          onSplitPages: _splitPages,
          onPickPdfToInsert: _pickPdfToInsert,
        ),
      ),
    );
  }

  Widget _buildHome() {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('PDFForge')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.picture_as_pdf, size: 80, color: scheme.primary),
                    const SizedBox(height: 20),
                    const Text('Nessun PDF aperto', style: TextStyle(fontSize: 18)),
                    const SizedBox(height: 8),
                    Text(
                      'Modifica, annota, firma, unisci e dividi PDF.\nTutto offline, sul tuo telefono.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: _busy ? null : _openPdf,
                      icon: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.file_open),
                      label: const Text('Apri PDF'),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 20),
              child: Text(
                'Nik Wonderland powered by Kreshnik Aliaj',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
