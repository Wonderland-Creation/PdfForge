import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../services/converters.dart';
import '../services/doc_scan.dart';
import '../services/files.dart';
import '../services/ocr.dart';
import 'actions.dart';
import 'common.dart';
import 'crop_page.dart';

/// Da foto a documento: fotocamera (stile scanner) o immagini dal telefono.
/// Ogni foto viene raddrizzata (bordi del foglio + prospettiva), si può
/// regolare a mano e si esporta come PDF o come immagine sistemata.
class ScanPage extends StatefulWidget {
  const ScanPage({super.key, this.startWithCamera = true});

  final bool startWithCamera;

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _Shot {
  _Shot() : id = UniqueKey();
  final Key id;

  AnalyzedPhoto? photo; // null finché l'analisi non è finita
  Corners? corners; // null = foto intera
  int turns = 0;
  bool manual = false; // angoli scelti a mano: l'auto non li tocca più
  Uint8List? result; // foto raddrizzata (anteprima e uscita)
  bool busy = true;
  String? error;
}

class _ScanPageState extends State<ScanPage> {
  final _picker = ImagePicker();
  final _pages = <_Shot>[];
  bool _documentMode = true;
  bool _autoStraighten = true;
  bool _ocr = false; // testo ricercabile con OCR

  bool get _busy => _pages.any((p) => p.busy);
  bool get _ready => _pages.isNotEmpty && !_busy && _pages.every((p) => p.result != null);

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
      _add([await shot.readAsBytes()]);
    } catch (e) {
      if (mounted) toast(context, 'Fotocamera non disponibile: ${describeError(e)}');
    }
  }

  Future<void> _gallery() async {
    try {
      final images = await Files.pickImages();
      if (images.isEmpty || !mounted) return;
      _add([for (final i in images) i.bytes]);
    } catch (e) {
      if (mounted) toast(context, 'Impossibile leggere le immagini: ${describeError(e)}');
    }
  }

  /// Analizza le foto una alla volta (memoria: sono immagini da 12+ MP).
  Future<void> _add(List<Uint8List> raw) async {
    final shots = [for (final _ in raw) _Shot()];
    setState(() => _pages.addAll(shots));
    for (var i = 0; i < raw.length; i++) {
      final s = shots[i];
      try {
        s.photo = await compute(analyzePhoto, raw[i]);
        s.corners = _autoStraighten ? s.photo!.corners : null;
        await _render(s);
      } catch (e) {
        s.error = describeError(e);
        s.busy = false;
      }
      if (mounted) setState(() {});
    }
  }

  Future<void> _render(_Shot s) async {
    final photo = s.photo;
    if (photo == null) return;
    s.busy = true;
    if (mounted) setState(() {});
    try {
      final c = s.corners;
      s.result = (c == null && s.turns == 0)
          ? photo.jpeg
          : await compute(_straighten, (photo.jpeg, c ?? fullFrame, s.turns));
      s.error = null;
    } catch (e) {
      s.error = describeError(e);
    } finally {
      s.busy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _setAuto(bool v) async {
    setState(() => _autoStraighten = v);
    for (final s in [..._pages]) {
      if (s.manual || s.photo == null) continue;
      s.corners = v ? s.photo!.corners : null;
      await _render(s);
    }
  }

  Future<void> _edit(_Shot s) async {
    final photo = s.photo;
    if (photo == null || s.busy) return;
    final r = await Navigator.of(context).push(MaterialPageRoute<CropResult>(
      builder: (_) => CropPage(
        photo: photo.jpeg,
        width: photo.width,
        height: photo.height,
        corners: s.corners ?? photo.corners ?? fullFrame,
        autoCorners: photo.corners,
        quarterTurns: s.turns,
      ),
    ));
    if (r == null || !mounted) return;
    s
      ..corners = r.corners
      ..turns = r.quarterTurns
      ..manual = true;
    await _render(s);
  }

  Future<List<Uint8List>> _preparePages(void Function(String) setLabel) async {
    final shots = [for (final p in _pages) p.result!];
    final doc = _documentMode;
    final prepared = <Uint8List>[];
    for (var i = 0; i < shots.length; i++) {
      setLabel('Pagina ${i + 1} di ${shots.length}…');
      prepared.add(await compute(_prepare, (shots[i], doc)));
    }
    return prepared;
  }

  String _baseName() {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Scansione_${now.year}-${two(now.month)}-${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}';
  }

  Future<void> _createPdf() async {
    if (!_ready) return;
    final ocr = _ocr && await Ocr.isReady();
    if (!mounted) return;
    final pdf = await runTask(context, 'Preparo le pagine…', (setLabel) async {
      final prepared = await _preparePages(setLabel);
      setLabel('Creo il PDF…');
      final pdf = await compute(imagesToPdf, prepared);
      if (!ocr) return pdf;
      final result = await Ocr.run(pdf,
          onPage: (i, n) => setLabel(i < n ? 'Riconosco il testo… pagina ${i + 1} di $n' : 'Salvo…'));
      return result.bytes;
    });
    if (pdf != null && mounted) {
      await showResult(context, bytes: pdf, fileName: '${_baseName()}.pdf');
    }
  }

  Future<void> _saveImages() async {
    if (!_ready) return;
    final base = _baseName();
    final out = await runTask(context, 'Preparo le immagini…', (setLabel) async {
      final prepared = await _preparePages(setLabel);
      if (prepared.length == 1) return (prepared.first, '$base.jpg');
      setLabel('Creo lo ZIP…');
      return (await compute(_zip, (prepared, base)), '${base}_immagini.zip');
    });
    if (out != null && mounted) {
      await showResult(context, bytes: out.$1, fileName: out.$2);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(_pages.isEmpty ? 'Da foto a documento' : '${_pages.length} pagine'),
      ),
      body: Column(
        children: [
          SwitchListTile(
            value: _autoStraighten,
            onChanged: _setAuto,
            title: const Text('Raddrizza automaticamente'),
            subtitle: const Text('Trova i bordi del foglio e corregge la prospettiva'),
          ),
          SwitchListTile(
            value: _documentMode,
            onChanged: (v) => setState(() => _documentMode = v),
            title: const Text('Effetto scanner'),
            subtitle: const Text('Toglie le ombre, carta bianca e testo nitido'),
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
            subtitle: const Text('Solo PDF: puoi cercare e copiare il testo'),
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
                      final thumb = p.result;
                      return ListTile(
                        key: p.id,
                        onTap: () => _edit(p),
                        leading: SizedBox(
                          width: 48,
                          height: 64,
                          child: thumb == null && p.error != null
                              ? Icon(Icons.broken_image_outlined, color: scheme.error)
                              : thumb == null
                              ? const Center(
                                  child: SizedBox(
                                      width: 22,
                                      height: 22,
                                      child: CircularProgressIndicator(strokeWidth: 2)))
                              : ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: Image.memory(thumb,
                                      fit: BoxFit.cover, cacheWidth: 160, gaplessPlayback: true),
                                ),
                        ),
                        title: Text('Pagina ${i + 1}'),
                        subtitle: Text(
                          p.error != null
                              ? 'Errore: ${p.error}'
                              : p.busy
                                  ? 'Raddrizzo…'
                                  : p.photo?.corners == null && !p.manual && _autoStraighten
                                      ? 'Foglio non trovato: tocca per scegliere gli angoli'
                                      : 'Tocca per regolare · trascina per spostare',
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.crop_rotate),
                              tooltip: 'Regola angoli e rotazione',
                              onPressed: p.busy ? null : () => _edit(p),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline),
                              tooltip: 'Elimina pagina',
                              onPressed: () => setState(() => _pages.remove(p)),
                            ),
                          ],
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
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _ready ? _saveImages : null,
                          icon: const Icon(Icons.image),
                          label: const Text('Salva immagine'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _ready ? _createPdf : null,
                          icon: const Icon(Icons.picture_as_pdf),
                          label: const Text('Crea PDF'),
                        ),
                      ),
                    ],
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

Uint8List _straighten((Uint8List, Corners, int) a) => straightenJpeg(a.$1, a.$2, a.$3);

Uint8List _zip((List<Uint8List>, String) a) => zipJpegs(a.$1, a.$2);
