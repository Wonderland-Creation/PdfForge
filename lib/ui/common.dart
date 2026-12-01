import 'dart:typed_data';

import 'package:flutter/material.dart';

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
  final s = e.toString();
  if (s.contains('Password') || s.contains('password') || s.contains('encrypt')) {
    return 'Il PDF è protetto da password';
  }
  if (e is FormatException) return e.message;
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

/// Foglio con il risultato di un'operazione: salva, condividi e, per i PDF,
/// apri nell'editor.
Future<void> showResult(
  BuildContext context, {
  required Uint8List bytes,
  required String fileName,
  String? detail,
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
                    openEditor(context, bytes, fileName);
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

void openEditor(BuildContext context, Uint8List bytes, String name, {bool sign = false}) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
        builder: (_) => EditorPage(bytes: bytes, name: name, signOnOpen: sign)),
  );
}
