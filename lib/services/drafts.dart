/// Bozze automatiche: le modifiche non ancora salvate restano in una cartella
/// privata del telefono (esclusa dal backup) finché non si salva o si scarta.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'android.dart';

class Draft {
  const Draft({required this.id, required this.name, required this.savedAt, this.uri});
  final String id;
  final String name;
  final DateTime savedAt;

  /// Il file da cui viene, per poterci salvare sopra.
  final String? uri;
}

class Drafts {
  Drafts._();

  /// Bozze da riprendere (non quelle aperte ora), dalla più recente.
  static final pending = ValueNotifier<List<Draft>>(const []);

  static Directory? _dir;
  static Future<Directory> _folder() async =>
      _dir ??= await Directory(await Android.draftsDir()).create(recursive: true);

  /// Per le prove, che usano ogni volta una cartella nuova.
  @visibleForTesting
  static void forgetFolder() {
    _dir = null;
    pending.value = const [];
  }

  static Future<File> _pdf(String id) async => File('${(await _folder()).path}/$id.pdf');
  static Future<File> _info(String id) async => File('${(await _folder()).path}/$id.json');

  static Future<void> refresh() async {
    if (!Android.available) return;
    try {
      final held = await Android.held();
      final out = <Draft>[];
      for (final f in (await _folder()).listSync().whereType<File>()) {
        final file = f.uri.pathSegments.last;
        if (!file.endsWith('.json')) continue;
        final id = file.substring(0, file.length - 5);
        if (held.contains(id) || !(await _pdf(id)).existsSync()) continue;
        final m = jsonDecode(await f.readAsString()) as Map<String, Object?>;
        out.add(Draft(
          id: id,
          name: m['name']! as String,
          savedAt: DateTime.parse(m['savedAt']! as String),
          uri: m['uri'] as String?,
        ));
      }
      out.sort((a, b) => b.savedAt.compareTo(a.savedAt));
      pending.value = out;
    } catch (e) {
      debugPrint('Bozze non leggibili: $e');
    }
  }

  static Future<Uint8List> read(String id) async => (await _pdf(id)).readAsBytes();

  static Future<void> write(String id, Uint8List bytes, {required String name, String? uri}) async {
    // Prima un file temporaneo, poi lo scambio: se il telefono si spegne a
    // metà resta la bozza precedente.
    Future<void> put(File f, List<int> data) async {
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsBytes(data, flush: true);
      await tmp.rename(f.path);
    }

    await put(await _pdf(id), bytes);
    await put(
        await _info(id),
        utf8.encode(jsonEncode(
            {'name': name, 'uri': ?uri, 'savedAt': DateTime.now().toIso8601String()})));
  }

  static Future<void> delete(String id, {String? uri}) async {
    for (final f in [await _info(id), await _pdf(id)]) {
      if (f.existsSync()) await f.delete();
    }
    if (uri != null) await Android.release(uri);
    await refresh();
  }
}
