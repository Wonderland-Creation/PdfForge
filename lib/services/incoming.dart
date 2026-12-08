/// PDF ricevuti da altre app tramite "Apri con" / "Condividi" (solo Android).
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'files.dart';

class IncomingFiles {
  IncomingFiles._();

  static const _channel = MethodChannel('pdfforge/incoming');

  /// Chiama [onFile] per il PDF con cui è stata avviata l'app e per ogni
  /// PDF ricevuto mentre è già aperta.
  static void listen({
    required void Function(PickedFile file) onFile,
    required void Function(String error) onError,
  }) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;

    Future<void> take() async {
      try {
        final m = await _channel.invokeMapMethod<String, Object?>('take');
        if (m == null) return;
        onFile(PickedFile(m['name']! as String, m['bytes']! as Uint8List));
      } on PlatformException catch (e) {
        onError(e.message ?? e.code);
      } on MissingPluginException {
        // build senza la MainActivity patchata: niente da fare
      }
    }

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'newFile') await take();
    });
    take();
  }
}
