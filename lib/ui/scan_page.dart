import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../services/converters.dart';
import '../services/files.dart';
import '../services/ocr.dart';
import 'actions.dart';
import 'common.dart';

/// Crea un PDF da foto: fotocamera (stile scanner) o immagini dal telefono.
class ScanPage extends StatefulWidget {
  const ScanPage({super.key, this.startWithCamera = true});

  final bool startWithCamera;

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _Shot {
  _Shot(this.bytes) : id = UniqueKey();
  final Uint8List bytes;
  final Key id;
}

class _ScanPageState extends State<ScanPage> {
  final _picker = ImagePicker();
  final _pages = <_Shot>[];
  bool _documentMode = true;
  bool _ocr = false; // testo ricercabile con OCR

  @override
  void initState() {
    super.initState();
    // Se il modello OCR è già sul telefono, l'OCR parte attivo.
    Ocr.isReady().then((ready) {
      if (ready && mounted) setState(() => _ocr = true);
    }).catchError((_) {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.startWithCamera ? _camera() : _gallery();
    });
  }

  Future<void> _camera() async {
    try {
      final shot = await _picker.pickImage(source: ImageSource.camera);
      if (shot == null) return;
      final bytes = await shot.readAsBytes();
      if (mounted) setState(() => _pages.add(_Shot(bytes)));
    } catch (e) {
      if (mounted) toast(context, 'Fotocamera non disponibile: ${describeError(e)}');
    }
  }

  Future<void> _gallery() async {
    try {
      final images = await Files.pickImages();
      if (images.isEmpty || !mounted) return;
      setState(() => _pages.addAll(images.map((i) => _Shot(i.bytes))));
    } catch (e) {
      if (mounted) toast(context, 'Impossibile leggere le immagini: ${describeError(e)}');
    }
  }

  Future<void> _create() async {
    if (_pages.isEmpty) return;
    final shots = [for (final p in _pages) p.bytes];
    final doc = _documentMode;
    final ocr = _ocr && await Ocr.isReady();
    if (!mounted) return;
    final pdf = await runTask(context, 'Preparo le pagine…', (setLabel) async {
      final prepared = <Uint8List>[];
      for (var i = 0; i < shots.length; i++) {
        setLabel('Pagina ${i + 1} di ${shots.length}…');
        prepared.add(await compute(_prepare, (shots[i], doc)));
      }
      setLabel('Creo il PDF…');
      final pdf = await compute(imagesToPdf, prepared);
      if (!ocr) return pdf;
      final result = await Ocr.run(pdf,
          onPage: (i, n) => setLabel(i < n ? 'Riconosco il testo… pagina ${i + 1} di $n' : 'Salvo…'));
      return result.bytes;
    });
    if (pdf != null && mounted) {
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final name = 'Scansione_${now.year}-${two(now.month)}-${two(now.day)}_'
          '${two(now.hour)}${two(now.minute)}.pdf';
      await showResult(context, bytes: pdf, fileName: name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(_pages.isEmpty ? 'Crea PDF da foto' : '${_pages.length} pagine'),
      ),
      body: Column(
        children: [
          SwitchListTile(
            value: _documentMode,
            onChanged: (v) => setState(() => _documentMode = v),
            title: const Text('Modalità documento'),
            subtitle: const Text('Bianco e nero ad alto contrasto, file più leggero'),
          ),
          SwitchListTile(
            value: _ocr,
            onChanged: (v) async {
              if (!v) {
                setState(() => _ocr = false);
                return;
              }
              final ready = await ensureOcrModel(context);
              if (mounted) setState(() => _ocr = ready);
            },
            title: const Text('Testo ricercabile (OCR)'),
            subtitle: const Text('Puoi cercare e copiare il testo del documento'),
          ),
          const Divider(height: 1),
          Expanded(
            child: _pages.isEmpty
                ? Center(
                    child: Text('Aggiungi pagine con la fotocamera o dalla galleria',
                        style: TextStyle(color: scheme.onSurfaceVariant)),
                  )
                : ReorderableListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: _pages.length,
                    onReorder: (from, to) => setState(() {
                      if (to > from) to--;
                      _pages.insert(to, _pages.removeAt(from));
                    }),
                    itemBuilder: (_, i) {
                      final p = _pages[i];
                      return ListTile(
                        key: p.id,
                        leading: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: Image.memory(p.bytes,
                              width: 48, height: 64, fit: BoxFit.cover, cacheWidth: 160),
                        ),
                        title: Text('Pagina ${i + 1}'),
                        subtitle: const Text('Tieni premuto e trascina per spostare'),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline),
                          tooltip: 'Elimina pagina',
                          onPressed: () => setState(() => _pages.removeAt(i)),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _camera,
                          icon: const Icon(Icons.photo_camera),
                          label: const Text('Fotocamera'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _gallery,
                          icon: const Icon(Icons.photo_library),
                          label: const Text('Galleria'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _pages.isEmpty ? null : _create,
                      icon: const Icon(Icons.picture_as_pdf),
                      label: const Text('Crea PDF'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Uint8List _prepare((Uint8List, bool) a) => prepareImage(a.$1, document: a.$2);
