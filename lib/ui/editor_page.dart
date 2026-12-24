import 'dart:async';
import 'dart:typed_data';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:pdf_document/pdf_document.dart';
import 'package:flutter/material.dart';

import '../services/android.dart';
import '../services/cie_identity.dart';
import '../services/drafts.dart';
import '../services/files.dart';
import '../services/converters.dart' show unlockedCopy;
import 'actions.dart';
import 'common.dart';
import 'sign_dialog.dart';

class EditorPage extends StatefulWidget {
  const EditorPage({
    super.key,
    required this.file,
    this.signOnOpen = false,
    this.unsaved = false,
    this.draftId,
  });

  final PickedFile file;

  /// Apre subito la firma digitale (dalla home, "Firma digitale").
  final bool signOnOpen;

  /// Il documento non è ancora salvato da nessuna parte (o è una bozza).
  final bool unsaved;

  /// Bozza da cui si riprende.
  final String? draftId;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

enum _Menu { share, sign, ocr, word, text, images, compress, rotate }

class _EditorPageState extends State<EditorPage> with WidgetsBindingObserver {
  // Sessione di modifica gestita da noi: serve per firmare digitalmente
  // (la firma diventa una nuova revisione, annullabile).
  late final PdfEditingController _session =
      PdfEditingController(widget.file.bytes, password: widget.file.password);
  late Uint8List _current = widget.file.bytes; // ultima versione con le modifiche

  // Il file su cui si salva: cambia con "Salva con nome".
  late String _name = widget.file.name;
  late String? _uri = widget.file.writable ? widget.file.uri : null;

  late bool _dirty = widget.unsaved;
  bool _signing = false;

  String get _base => baseNameOf(_name);
  PickedFile get _file => PickedFile(_name, _current, password: widget.file.password);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final draft = widget.draftId;
    if (draft != null) {
      _draftId = draft;
      Android.hold(draft).then((_) => Drafts.refresh());
    } else if (widget.unsaved) {
      _saveDraft();
    }
    if (widget.signOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _digitallySign();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _draftTimer?.cancel();
    final draft = _draftId;
    if (draft != null) Android.unhold(draft).then((_) => Drafts.refresh());
    // Il permesso sul file serve ancora solo se resta una bozza da riprendere.
    _draftWork.then((_) {
      final uri = _draftUri;
      if (_draftId == null && uri != null) Android.release(uri);
    });
    _session.dispose();
    super.dispose();
  }

  // Prima che Android possa chiudere l'app la bozza dev'essere aggiornata.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive && (_draftTimer?.isActive ?? false)) {
      _draftTimer!.cancel();
      _saveDraft();
    }
  }

  // ---------------------------------------------------------------- bozza

  String? _draftId;
  // File di cui la bozza conserva il permesso.
  late String? _draftUri = widget.draftId == null ? null : widget.file.uri;
  Timer? _draftTimer;
  Future<void> _draftWork = Future.value();

  void _changed(Uint8List bytes) {
    _current = bytes;
    if (!_dirty) setState(() => _dirty = true);
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(seconds: 2), _saveDraft);
  }

  /// Copia le modifiche nella cartella privata dell'app. Le scritture vanno
  /// una dopo l'altra.
  void _saveDraft() {
    if (!Android.available) return;
    _draftWork = _draftWork.then((_) async {
      if (!_dirty) return;
      try {
        final uri = _uri;
        if (_draftId == null) {
          final id = '${DateTime.now().microsecondsSinceEpoch}';
          await Android.hold(id);
          _draftId = id;
        }
        if (uri != null && uri != _draftUri) {
          final old = _draftUri;
          await Android.keep(uri);
          _draftUri = uri;
          if (old != null) await Android.release(old);
        }
        await Drafts.write(_draftId!, _current, name: _name, uri: uri);
      } catch (e) {
        debugPrint('Bozza non salvata: $e');
      }
    });
  }

  Future<void> _dropDraft() {
    _draftTimer?.cancel();
    return _draftWork = _draftWork.then((_) async {
      final id = _draftId;
      if (id == null) return;
      try {
        await Drafts.delete(id);
        await Android.unhold(id);
      } catch (e) {
        debugPrint('Bozza non eliminata: $e');
      }
      _draftId = null;
    });
  }

  // ------------------------------------------------------------ salvataggio

  /// Salva una copia dove vuole l'utente, senza cambiare il documento aperto.
  Future<bool> _export(Uint8List bytes, String fileName) async {
    try {
      final ok = await Files.save(bytes, fileName);
      if (ok && mounted) toast(context, 'Salvato: $fileName');
      return ok;
    } catch (e) {
      if (mounted) toast(context, 'Errore nel salvataggio: ${describeError(e)}');
      return false;
    }
  }

  Future<void> _saved(Uint8List bytes) async {
    // Se nel frattempo il documento è cambiato, la bozza serve ancora.
    if (!identical(bytes, _current) || !mounted) return;
    setState(() => _dirty = false);
    await _dropDraft();
  }

  /// Salva sul file aperto. Se non si può, chiede dove mettere una copia.
  Future<void> _onSave(Uint8List bytes) async {
    _current = bytes;
    final uri = _uri;
    if (uri == null) {
      await _onSaveNew(bytes, '$_base.pdf');
      return;
    }
    try {
      await Android.write(uri, bytes);
      if (mounted) toast(context, 'Salvato in «$_name»');
      await _saved(bytes);
    } catch (e) {
      if (!mounted) return;
      final copy = await confirm(context, 'Salvataggio non riuscito',
          'Non riesco a scrivere su «$_name» (${describeError(e)}). Vuoi salvare una copia?',
          'Salva una copia');
      if (copy) await _onSaveNew(bytes, '$_base.pdf');
    }
  }

  Future<void> _onSaveAs(Uint8List bytes) => _onSaveNew(bytes, '${_base}_modificato.pdf');

  /// Salva in un file nuovo, che diventa il documento aperto. True se salvato.
  Future<bool> _onSaveNew(Uint8List bytes, String fileName) async {
    _current = bytes;
    if (!Android.available) {
      final ok = await _export(bytes, fileName);
      if (ok) await _saved(bytes);
      return ok;
    }
    try {
      final file = await Android.createPdf(bytes, fileName);
      if (file == null || !mounted) return false;
      setState(() {
        _name = file.name;
        _uri = file.uri;
      });
      toast(context, 'Salvato: ${file.name}');
      await _saved(bytes);
      return true;
    } catch (e) {
      if (mounted) toast(context, 'Errore nel salvataggio: ${describeError(e)}');
      return false;
    }
  }

  Future<void> _onSplit(List<Uint8List> parts) async {
    var saved = 0;
    for (var i = 0; i < parts.length; i++) {
      if (await _export(parts[i], '${_base}_parte${i + 1}.pdf')) saved++;
    }
    if (mounted) toast(context, 'Salvate $saved di ${parts.length} parti');
  }

  Future<Uint8List?> _pickPdfToInsert() async {
    try {
      final f = await Files.pickPdf();
      if (f == null || !mounted) return null;
      final open = await unlockPdf(context, f);
      return open == null ? null : unlockedCopy(open.bytes, open.password);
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
      _changed(_session.bytes);
      // Il PDF firmato va salvato subito, con un nome che lo distingue.
      if (await _onSaveNew(_current, '${_base}_firmato.pdf') && mounted) _warnAfterSigning();
    } on CieCancelled {
      // l'utente ha rinunciato: il documento resta com'era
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
            _changed(_session.bytes);
          },
        ),
      ));
  }

  // ---------------------------------------------------------------- menu

  Future<void> _menu(_Menu m) async {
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
        await ocrFlow(context, file: _file);
      case _Menu.word:
        await pdfToWord(context, file: _file);
      case _Menu.text:
        await pdfToText(context, file: _file);
      case _Menu.images:
        await pdfToImagesFlow(context, file: _file);
      case _Menu.compress:
        await compressFlow(context, file: _file);
      case _Menu.rotate:
        await rotateFlow(context, file: _file);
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
      _dirty = false;
      await _dropDraft();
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
          title: Text(_dirty ? '• $_name' : _name, overflow: TextOverflow.ellipsis),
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
          documentId: '${widget.file.name}#${widget.file.bytes.length}',
          onDocumentChanged: _changed,
          onSave: _onSave,
          onSaveAs: _onSaveAs,
          onExportPages: (bytes) => _export(bytes, '${_base}_estratto.pdf'),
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
