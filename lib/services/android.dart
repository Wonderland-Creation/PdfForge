/// Canale con la parte Android dell'app (tool/android/MainActivity.kt).
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'files.dart';

/// Chi apre i PDF su questo telefono.
class DefaultPdfApp {
  const DefaultPdfApp({required this.isSelf, this.other, required this.hidden});

  final bool isSelf;

  /// Nome dell'altra app impostata come predefinita, se ce n'è una.
  final String? other;

  /// L'utente ha già risposto "Non ora".
  final bool hidden;
}

enum NfcState { missing, off, on }

enum CardEvent { ready, notCie, lost }

/// La carta si è staccata dal telefono durante la lettura.
class CardLostException implements Exception {
  const CardLostException();
}

class Android {
  Android._();

  static const _channel = MethodChannel('pdfforge/android');
  static bool get available => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static void Function()? _onFiles;
  static void Function(CardEvent)? _onCard;

  static void _listen() => _channel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'newFiles':
            _onFiles?.call();
          case 'card':
            _onCard?.call(CardEvent.values.byName(call.arguments as String));
        }
      });

  static PickedFile _file(Object? m) {
    final map = (m! as Map).cast<String, Object?>();
    return PickedFile(map['name']! as String, map['bytes']! as Uint8List,
        uri: map['uri'] as String?, writable: map['writable'] == true);
  }

  // --------------------------------------------------------------- file

  /// Riceve i PDF con cui è stata avviata l'app ("Apri con", "Condividi") e
  /// quelli che arrivano mentre è già aperta.
  static void listenFiles({
    required void Function(List<PickedFile> files) onFiles,
    required void Function(Object error) onError,
  }) {
    if (!available) return;
    Future<void> take() async {
      try {
        final list = await _channel.invokeListMethod<Object?>('take');
        if (list != null && list.isNotEmpty) onFiles(list.map(_file).toList());
      } catch (e) {
        onError(e);
      }
    }

    _onFiles = take;
    _listen();
    take();
  }

  static Future<PickedFile?> openPdf() async {
    final m = await _channel.invokeMethod<Object?>('openPdf');
    return m == null ? null : _file(m);
  }

  /// Chiede dove salvare un nuovo PDF. Null se annullato.
  static Future<({String uri, String name})?> createPdf(Uint8List bytes, String name) async {
    final m = await _channel
        .invokeMapMethod<String, Object?>('createPdf', {'bytes': bytes, 'name': name});
    return m == null ? null : (uri: m['uri']! as String, name: m['name']! as String);
  }

  /// Sostituisce il contenuto del file originale.
  static Future<void> write(String uri, Uint8List bytes) =>
      _channel.invokeMethod('write', {'uri': uri, 'bytes': bytes});

  static Future<bool> writable(String uri) async =>
      await _channel.invokeMethod<bool>('writable', uri) ?? false;

  /// Conserva (o restituisce) il permesso sul file dopo la chiusura dell'app.
  static Future<void> keep(String uri) => _channel.invokeMethod('keep', uri);
  static Future<void> release(String uri) => _channel.invokeMethod('release', uri);

  // -------------------------------------------------------------- bozze

  static Future<String> draftsDir() async => (await _channel.invokeMethod<String>('draftsDir'))!;
  static Future<void> hold(String id) => _channel.invokeMethod('hold', id);
  static Future<void> unhold(String id) => _channel.invokeMethod('unhold', id);
  static Future<Set<String>> held() async =>
      (await _channel.invokeListMethod<String>('held') ?? const []).toSet();

  // --------------------------------------------------- app predefinita

  static Future<DefaultPdfApp> defaultApp() async {
    final m = (await _channel.invokeMapMethod<String, Object?>('defaultApp'))!;
    return DefaultPdfApp(
        isSelf: m['state'] == 'self', other: m['app'] as String?, hidden: m['hidden'] == true);
  }

  /// Apre la scelta di Android con il PDF di prova [sample], oppure le
  /// impostazioni dell'app oggi predefinita. True = scelta aperta.
  static Future<bool> chooseDefault(Uint8List sample) async =>
      await _channel.invokeMethod<String>('chooseDefault', sample) == 'chooser';

  static Future<void> hideDefaultHint() => _channel.invokeMethod('hideDefaultHint');

  // ---------------------------------------------------------------- NFC

  static Future<NfcState> nfcState() async {
    if (!available) return NfcState.missing;
    return switch (await _channel.invokeMethod<String>('nfcState')) {
      'on' => NfcState.on,
      'off' => NfcState.off,
      _ => NfcState.missing,
    };
  }

  static Future<void> nfcSettings() => _channel.invokeMethod('nfcSettings');

  static Future<void> startReader(void Function(CardEvent event) onCard) {
    _onCard = onCard;
    _listen();
    return _channel.invokeMethod('nfcStart');
  }

  static Future<void> stopReader() {
    _onCard = null;
    return _channel.invokeMethod('nfcStop');
  }

  static Future<Uint8List> transceive(Uint8List apdu) async {
    try {
      return (await _channel.invokeMethod<Uint8List>('transceive', apdu))!;
    } on PlatformException {
      throw const CardLostException();
    }
  }
}
