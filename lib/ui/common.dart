import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:pdf_cos/pdf_cos.dart' show CosPasswordException;

import '../services/converters.dart';
import '../services/files.dart';
import 'editor_page.dart';

String formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));
}

/// Messaggio d'errore leggibile per i problemi più comuni.
String describeError(Object e) {
  if (e is FormatException) return e.message;
  if (e is PlatformException) return e.message ?? e.code;
  if (e is CosPasswordException) return 'Il PDF è protetto da password';
  final s = e.toString();
  return s.length > 160 ? '${s.substring(0, 160)}…' : s;
}

/// Esegue [work] mostrando un dialog di attesa. Ritorna null in caso di
/// errore (già mostrato all'utente).
Future<T?> runTask<T>(
  BuildContext context,
  String label,
  Future<T> Function(void Function(String label) setLabel) work,
) async {
  final progress = ValueNotifier<String>(label);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const SizedBox(width: 28, height: 28, child: CircularProgressIndicator()),
            const SizedBox(width: 20),
            Expanded(
              child: ValueListenableBuilder<String>(
                valueListenable: progress,
                builder: (_, v, __) => Text(v),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  // Lascia disegnare il dialog prima di partire con il lavoro pesante.
  await Future<void>.delayed(const Duration(milliseconds: 80));
  try {
    return await work((l) => progress.value = l);
  } catch (e) {
    if (context.mounted) toast(context, 'Errore: ${describeError(e)}');
    return null;
  } finally {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
  }
}

/// Domanda con conferma. True solo se l'utente accetta.
Future<bool> confirm(BuildContext context, String title, String body, String ok,
        {String cancel = 'Annulla'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
        ],
      ),
    ) ??
    false;

/// Verifica che [file] sia un PDF leggibile e, se è protetto, chiede la
/// password. Null se l'utente rinuncia o il file non si può aprire.
Future<PickedFile?> unlockPdf(BuildContext context, PickedFile file) async {
  var password = file.password;
  var wrong = false;
  while (true) {
    final access = await compute(_probe, (file.bytes, password));
    if (!context.mounted) return null;
    if (access == PdfAccess.ok) return file.withPassword(password);
    if (access == PdfAccess.damaged) {
      toast(context, '«${file.name}» è danneggiato o non è un PDF');
      return null;
    }
    final typed = await showDialog<String>(
      context: context,
      builder: (_) => _PasswordDialog(file.name, wrong: wrong),
    );
    if (typed == null || !context.mounted) return null;
    password = typed;
    wrong = true;
  }
}

PdfAccess _probe((Uint8List, String) a) => probePdf(a.$1, a.$2);

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog(this.name, {required this.wrong});
  final String name;
  final bool wrong;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _text = TextEditingController();
  bool _hidden = true;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _ok() {
    if (_text.text.isNotEmpty) Navigator.pop(context, _text.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('PDF protetto'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Per aprire «${widget.name}» serve la password.'),
            const SizedBox(height: 16),
            TextField(
              controller: _text,
              autofocus: true,
              obscureText: _hidden,
              onSubmitted: (_) => _ok(),
              decoration: InputDecoration(
                labelText: 'Password',
                errorText: widget.wrong ? 'Password errata, riprova' : null,
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: _hidden ? 'Mostra' : 'Nascondi',
                  icon: Icon(_hidden ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => _hidden = !_hidden),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annulla')),
          FilledButton(onPressed: _ok, child: const Text('Apri')),
        ],
      );
}

/// Foglio con il risultato di un'operazione: salva, condividi e, per i PDF,
/// apri nell'editor.
Future<void> showResult(
  BuildContext context, {
  required Uint8List bytes,
  required String fileName,
  String? detail,
  String password = '',
}) {
  final isPdf = fileName.toLowerCase().endsWith('.pdf');
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(_iconFor(fileName), size: 36, color: Theme.of(sheet).colorScheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(fileName,
                          style: Theme.of(sheet).textTheme.titleMedium,
                          overflow: TextOverflow.ellipsis),
                      Text(detail ?? formatSize(bytes.length),
                          style: Theme.of(sheet).textTheme.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            if (isPdf)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FilledButton.icon(
                  icon: const Icon(Icons.edit_note),
                  label: const Text('Apri nell\'editor'),
                  onPressed: () {
                    Navigator.pop(sheet);
                    openEditor(context, PickedFile(fileName, bytes, password: password),
                        unsaved: true);
                  },
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.save_alt),
                    label: const Text('Salva'),
                    onPressed: () async {
                      try {
                        if (await Files.save(bytes, fileName) && sheet.mounted) {
                          toast(sheet, 'Salvato: $fileName');
                          Navigator.pop(sheet);
                        }
                      } catch (e) {
                        if (sheet.mounted) toast(sheet, 'Errore: ${describeError(e)}');
                      }
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.share),
                    label: const Text('Condividi'),
                    onPressed: () async {
                      try {
                        await Files.share(bytes, fileName);
                      } catch (e) {
                        if (sheet.mounted) toast(sheet, 'Errore: ${describeError(e)}');
                      }
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

IconData _iconFor(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.pdf')) return Icons.picture_as_pdf;
  if (n.endsWith('.docx')) return Icons.description;
  if (n.endsWith('.txt')) return Icons.notes;
  if (n.endsWith('.zip') || n.endsWith('.jpg')) return Icons.image;
  return Icons.insert_drive_file;
}

/// Apre [file] nell'editor. [unsaved]: non è ancora stato salvato da nessuna
/// parte, quindi va protetto subito con una bozza. [draftId]: ripresa di una
/// bozza esistente.
Future<void> openEditor(BuildContext context, PickedFile file,
        {bool sign = false, bool unsaved = false, String? draftId}) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
          builder: (_) =>
              EditorPage(file: file, signOnOpen: sign, unsaved: unsaved, draftId: draftId)),
    );
