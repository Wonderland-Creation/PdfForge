import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:dart_pdf_editor_assets/dart_pdf_editor_assets.dart';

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
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Uint8List? _pdfBytes;
  String _fileName = '';

  Future<void> _pickPdf() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      withData: true,
    );
    if (result != null && result.files.single.bytes != null) {
      setState(() {
        _pdfBytes = result.files.single.bytes;
        _fileName = result.files.single.name;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // Se un PDF è aperto, mostra l'editor
    if (_pdfBytes != null) {
      return Scaffold(
        appBar: AppBar(title: Text(_fileName)),
        body: PdfEditorView(
          bytes: _pdfBytes!,
          onSave: (newBytes) {
             ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('PDF modificato!')),
            );
          },
        ),
      );
    }

    // Altrimenti, mostra la Home con la scritta in basso
    return Scaffold(
      appBar: AppBar(title: const Text('PDFForge')),
      body: Stack(
        children: [
          // Contenuto centrale
          Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.picture_as_pdf, size: 80, color: Colors.indigo),
                const SizedBox(height: 20),
                const Text('Nessun PDF aperto', style: TextStyle(fontSize: 18)),
                const SizedBox(height: 20),
                ElevatedButton.icon(
                  onPressed: _pickPdf,
                  icon: const Icon(Icons.file_open),
                  label: const Text('Scegli PDF'),
                ),
              ],
            ),
          ),
          
          // Scritta in basso in piccolo
          Positioned(
            bottom: 20,
            left: 0,
            right: 0,
            child: Text(
              'Nik Wonderland powered by Kreshnik Aliaj',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11, 
                color: Colors.grey.shade600, 
                fontWeight: FontWeight.w500,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
