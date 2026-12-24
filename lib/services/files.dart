/// Selezione, salvataggio e condivisione file.
library;

import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';

import 'android.dart';

class PickedFile {
  const PickedFile(this.name, this.bytes, {this.uri, this.writable = false, this.password = ''});
  final String name;
  final Uint8List bytes;

  /// Indirizzo Android del file e se ci si può salvare sopra.
  final String? uri;
  final bool writable;

  /// Password con cui si apre il PDF, vuota se non è protetto.
  final String password;

  PickedFile withPassword(String password) =>
      PickedFile(name, bytes, uri: uri, writable: writable, password: password);

  String get extension {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i + 1).toLowerCase();
  }

  String get baseName {
    final i = name.lastIndexOf('.');
    return i <= 0 ? name : name.substring(0, i);
  }
}

class Files {
  Files._();

  static const mimeTypes = {
    'pdf': 'application/pdf',
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'txt': 'text/plain',
    'zip': 'application/zip',
    'jpg': 'image/jpeg',
    'png': 'image/png',
  };

  static String mimeFor(String fileName) {
    final i = fileName.lastIndexOf('.');
    final ext = i < 0 ? '' : fileName.substring(i + 1).toLowerCase();
    return mimeTypes[ext] ?? 'application/octet-stream';
  }

  /// Un solo file con una delle [extensions]. Null se annullato.
  static Future<PickedFile?> pickOne(List<String> extensions) async {
    final f = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    if (f == null) return null;
    return PickedFile(f.name, await f.readAsBytes());
  }

  /// Un PDF, con il permesso di salvarci sopra quando Android lo consente.
  static Future<PickedFile?> pickPdf() =>
      Android.available ? Android.openPdf() : pickOne(['pdf']);

  /// Uno o più file. Lista vuota se annullato.
  static Future<List<PickedFile>> pickMany(List<String> extensions) async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    return [for (final f in files) PickedFile(f.name, await f.readAsBytes())];
  }

  /// Uno o più file immagine dalla memoria del telefono.
  static Future<List<PickedFile>> pickImages() async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    return [for (final f in files) PickedFile(f.name, await f.readAsBytes())];
  }

  /// Salva tramite il selettore di sistema. True se salvato.
  static Future<bool> save(Uint8List bytes, String fileName) async {
    final uri = await FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeFor(fileName),
    );
    return uri != null;
  }

  /// Apre il menu di condivisione di Android (WhatsApp, email, Drive...).
  static Future<void> share(Uint8List bytes, String fileName) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile.fromData(bytes, mimeType: mimeFor(fileName))],
        fileNameOverrides: [fileName],
      ),
    );
  }
}
