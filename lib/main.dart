import 'package:dart_pdf_editor_assets/dart_pdf_editor_assets.dart';
import 'package:flutter/material.dart';

import 'services/android.dart';
import 'services/drafts.dart';
import 'services/files.dart';
import 'services/licenses.dart';
import 'ui/actions.dart';
import 'ui/common.dart';
import 'ui/home_cards.dart';
import 'ui/merge_page.dart';
import 'ui/scan_page.dart';
import 'ui/text_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  registerBundledEditorAssets();
  registerLicenses();
  runApp(const PdfForgeApp());
}

final _navigatorKey = GlobalKey<NavigatorState>();

class PdfForgeApp extends StatefulWidget {
  const PdfForgeApp({super.key});

  @override
  State<PdfForgeApp> createState() => _PdfForgeAppState();
}

class _PdfForgeAppState extends State<PdfForgeApp> {
  @override
  void initState() {
    super.initState();
    // Il Navigator esiste solo dopo il primo frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Drafts.refresh();
      Android.listenFiles(
        onFiles: _received,
        onError: (e) {
          final ctx = _navigatorKey.currentContext;
          if (ctx != null) toast(ctx, 'Impossibile aprire il PDF: ${describeError(e)}');
        },
      );
    });
  }

  /// PDF arrivati da un'altra app: uno si apre, più di uno si uniscono.
  Future<void> _received(List<PickedFile> files) async {
    final ctx = _navigatorKey.currentContext;
    if (ctx == null) return;
    if (files.length > 1) {
      _push(ctx, MergePage(files: files));
      return;
    }
    final f = await unlockPdf(ctx, files.single);
    if (f != null && ctx.mounted) await openEditor(ctx, f);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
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

class _Tool {
  const _Tool(this.icon, this.label, this.onTap);
  final IconData icon;
  final String label;
  final void Function(BuildContext) onTap;
}

void _push(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

final _sections = <(String, List<_Tool>)>[
  (
    'Crea PDF',
    [
      _Tool(Icons.document_scanner, 'Scansiona', (c) => _push(c, const ScanPage())),
      _Tool(Icons.crop_rotate, 'Raddrizza foto',
          (c) => _push(c, const ScanPage(startWithCamera: false))),
      _Tool(Icons.edit_note, 'Da testo', (c) => _push(c, const TextPage())),
      _Tool(Icons.note_add, 'Pagina vuota', newBlankPdf),
    ],
  ),
  (
    'Converti',
    [
      _Tool(Icons.upload_file, 'Word / TXT → PDF', officeToPdf),
      _Tool(Icons.description, 'PDF → Word', (c) => pdfToWord(c)),
      _Tool(Icons.notes, 'PDF → Testo', (c) => pdfToText(c)),
      _Tool(Icons.image, 'PDF → Immagini', (c) => pdfToImagesFlow(c)),
    ],
  ),
  (
    'Strumenti',
    [
      _Tool(Icons.verified_user, 'Firma digitale', signPdfFromDevice),
      _Tool(Icons.text_fields, 'OCR testo', (c) => ocrFlow(c)),
      _Tool(Icons.merge_type, 'Unisci PDF', (c) => _push(c, const MergePage())),
      _Tool(Icons.compress, 'Comprimi', (c) => compressFlow(c)),
      _Tool(Icons.rotate_90_degrees_cw, 'Ruota pagine', (c) => rotateFlow(c)),
    ],
  ),
];

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('PDFForge'), actions: const [HomeMenu()]),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: [
            const DraftsCard(),
            Card(
              color: scheme.primaryContainer,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => openPdfFromDevice(context),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    children: [
                      Icon(Icons.picture_as_pdf, size: 44, color: scheme.onPrimaryContainer),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Apri PDF',
                                style: text.titleLarge?.copyWith(color: scheme.onPrimaryContainer)),
                            Text('Modifica, annota, firma, cerca',
                                style: text.bodyMedium?.copyWith(color: scheme.onPrimaryContainer)),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right, color: scheme.onPrimaryContainer),
                    ],
                  ),
                ),
              ),
            ),
            const DefaultAppCard(),
            for (final (title, tools) in _sections) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
                child: Text(title, style: text.titleMedium),
              ),
              GridView.count(
                crossAxisCount: 4,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.78,
                children: [for (final t in tools) _ToolTile(t)],
              ),
            ],
            const SizedBox(height: 28),
            Text(
              'Tutto offline: i tuoi file non lasciano il telefono',
              textAlign: TextAlign.center,
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 6),
            Text(
              'Nik Wonderland powered by Kreshnik Aliaj',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolTile extends StatelessWidget {
  const _ToolTile(this.tool);
  final _Tool tool;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => tool.onTap(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(tool.icon, color: scheme.primary, size: 28),
              const SizedBox(height: 6),
              Text(
                tool.label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
