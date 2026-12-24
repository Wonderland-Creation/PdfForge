/// Riquadri della schermata iniziale: bozze da riprendere e app predefinita.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/android.dart';
import '../services/doc_model.dart';
import '../services/drafts.dart';
import '../services/files.dart';
import '../services/pdf_writer.dart';
import 'common.dart';

/// Modifiche rimaste senza salvataggio (app chiusa, telefono spento…).
class DraftsCard extends StatelessWidget {
  const DraftsCard({super.key});

  static String _when(DateTime d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final now = DateTime.now();
    final today = d.year == now.year && d.month == now.month && d.day == now.day;
    return '${today ? 'oggi' : '${two(d.day)}/${two(d.month)}'} alle ${two(d.hour)}:${two(d.minute)}';
  }

  Future<void> _resume(BuildContext context, Draft d) async {
    try {
      final uri = d.uri;
      final file = PickedFile(d.name, await Drafts.read(d.id),
          uri: uri, writable: uri != null && await Android.writable(uri));
      if (!context.mounted) return;
      final open = await unlockPdf(context, file);
      if (open != null && context.mounted) {
        await openEditor(context, open, unsaved: true, draftId: d.id);
      }
    } catch (e) {
      if (context.mounted) toast(context, 'Bozza non leggibile: ${describeError(e)}');
    }
  }

  Future<void> _discard(BuildContext context, Draft d) async {
    if (await confirm(context, 'Eliminare la bozza?',
        'Le modifiche non salvate a «${d.name}» andranno perse.', 'Elimina')) {
      await Drafts.delete(d.id, uri: d.uri);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<List<Draft>>(
        valueListenable: Drafts.pending,
        builder: (context, drafts, _) => drafts.isEmpty
            ? const SizedBox.shrink()
            : Card(
                margin: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                      child: Text('Modifiche non salvate',
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    for (final d in drafts)
                      ListTile(
                        title: Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text('Ultima modifica ${_when(d.savedAt)}'),
                        onTap: () => _resume(context, d),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                                onPressed: () => _resume(context, d), child: const Text('Riprendi')),
                            IconButton(
                              icon: const Icon(Icons.delete_outline),
                              tooltip: 'Elimina la bozza',
                              onPressed: () => _discard(context, d),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 4),
                  ],
                ),
              ),
      );
}

/// L'utente è nelle impostazioni di un'altra app per toglierle la preferenza.
bool _clearingOther = false;

/// Accompagna l'utente nella scelta di PDFForge come app per i PDF. Android
/// non permette a un'app di impostarsi da sola: decide sempre l'utente.
Future<void> setAsDefaultPdfApp(BuildContext context) async {
  if (!Android.available) return;
  final now = await Android.defaultApp();
  if (!context.mounted) return;
  if (now.isSelf) {
    toast(context, 'PDFForge è già l\'app predefinita per i PDF');
    return;
  }
  if (_clearingOther && now.other == null) {
    // tornato dalle impostazioni: ora si può scegliere davvero
    _clearingOther = false;
    await Android.chooseDefault(await _sample());
    return;
  }
  final other = now.other;
  final go = await confirm(
    context,
    'Aprire sempre i PDF con PDFForge',
    other == null
        ? 'Android ora ti chiede con quale app aprire un PDF di prova: tocca PDFForge e poi «Sempre».'
        : 'Oggi i PDF si aprono con $other. Nella schermata che si apre tocca «Apri per '
            'impostazione predefinita» (o «Imposta come predefinita») e poi «Cancella preferenze '
            'predefinite». Quando torni qui compare la scelta: tocca PDFForge e poi «Sempre».',
    'Continua',
  );
  if (!go) return;
  _clearingOther = !await Android.chooseDefault(await _sample());
}

Future<Uint8List> _sample() => blocksToPdf([
      const DocBlock(DocBlockKind.paragraph, runs: [
        DocRun('PDF di prova creato da PDFForge per scegliere l\'app predefinita. Puoi chiuderlo.'),
      ]),
    ], title: 'Prova PDFForge');

class DefaultAppCard extends StatefulWidget {
  const DefaultAppCard({super.key});

  @override
  State<DefaultAppCard> createState() => _DefaultAppCardState();
}

class _DefaultAppCardState extends State<DefaultAppCard> with WidgetsBindingObserver {
  DefaultPdfApp? _now;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Al ritorno dalla scelta di Android il riquadro si aggiorna.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    if (!Android.available) return;
    try {
      final before = _now;
      final now = await Android.defaultApp();
      if (!mounted) return;
      setState(() => _now = now);
      if (now.isSelf && before != null && !before.isSelf) {
        toast(context, 'Fatto: i PDF ora si aprono con PDFForge');
      } else if (_clearingOther && now.other == null) {
        await setAsDefaultPdfApp(context);
      }
    } catch (e) {
      debugPrint('App predefinita non leggibile: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = _now;
    if (now == null || now.isSelf || now.hidden) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.fromLTRB(4, 8, 4, 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Apri sempre i PDF con PDFForge?', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(now.other == null
                ? 'Adesso Android chiede ogni volta quale app usare.'
                : 'Adesso si aprono con ${now.other}.'),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () async {
                    await Android.hideDefaultHint();
                    await _check();
                  },
                  child: const Text('Non ora'),
                ),
                TextButton(
                    onPressed: () => setAsDefaultPdfApp(context), child: const Text('Imposta')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

enum _HomeAction { defaultApp, licenses }

class HomeMenu extends StatelessWidget {
  const HomeMenu({super.key});

  @override
  Widget build(BuildContext context) => PopupMenuButton<_HomeAction>(
        tooltip: 'Altro',
        onSelected: (a) {
          switch (a) {
            case _HomeAction.defaultApp:
              setAsDefaultPdfApp(context);
            case _HomeAction.licenses:
              showLicensePage(context: context, applicationName: 'PDFForge');
          }
        },
        itemBuilder: (_) => [
          if (Android.available)
            const PopupMenuItem(
                value: _HomeAction.defaultApp, child: Text('App predefinita per i PDF')),
          const PopupMenuItem(value: _HomeAction.licenses, child: Text('Licenze')),
        ],
      );
}
