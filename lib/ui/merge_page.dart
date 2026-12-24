import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';

import '../services/converters.dart';
import '../services/files.dart';
import 'common.dart';

/// Unisce più PDF nell'ordine scelto.
class MergePage extends StatefulWidget {
  const MergePage({super.key, this.files = const []});

  /// PDF già ricevuti da un'altra app con "Condividi".
  final List<PickedFile> files;

  @override
  State<MergePage> createState() => _MergePageState();
}

class _Item {
  _Item(this.file) : id = UniqueKey();
  final PickedFile file;
  final Key id;
}

class _MergePageState extends State<MergePage> {
  final _items = <_Item>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => widget.files.isEmpty ? _add() : _addAll(widget.files));
  }

  Future<void> _add() async {
    try {
      final files = await Files.pickMany(['pdf']);
      await _addAll(files);
    } catch (e) {
      if (mounted) toast(context, 'Impossibile leggere i file: ${describeError(e)}');
    }
  }

  Future<void> _addAll(List<PickedFile> files) async {
    for (final f in files) {
      if (!mounted) return;
      final open = await unlockPdf(context, f);
      if (open != null && mounted) setState(() => _items.add(_Item(open)));
    }
  }

  Future<void> _merge() async {
    final pdfs = [for (final i in _items) i.file.bytes];
    final passwords = [for (final i in _items) i.file.password];
    final out = await runTask(
        context, 'Unisco ${pdfs.length} PDF…', (_) => compute(_mergeAll, (pdfs, passwords)));
    if (out != null && mounted) {
      final first = _items.first.file;
      await showResult(context,
          bytes: out,
          fileName: '${first.baseName}_unito.pdf',
          password: first.password,
          detail: first.password.isEmpty
              ? null
              : '${formatSize(out.length)} · protetto con la password del primo PDF');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Unisci PDF')),
      body: Column(
        children: [
          Expanded(
            child: _items.isEmpty
                ? const Center(child: Text('Aggiungi almeno due PDF'))
                : ReorderableListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: _items.length,
                    onReorder: (from, to) => setState(() {
                      if (to > from) to--;
                      _items.insert(to, _items.removeAt(from));
                    }),
                    itemBuilder: (_, i) {
                      final it = _items[i];
                      return ListTile(
                        key: it.id,
                        leading: CircleAvatar(child: Text('${i + 1}')),
                        title: Text(it.file.name, overflow: TextOverflow.ellipsis),
                        subtitle: Text(formatSize(it.file.bytes.length)),
                        trailing: IconButton(
                          icon: const Icon(Icons.close),
                          tooltip: 'Rimuovi',
                          onPressed: () => setState(() => _items.removeAt(i)),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _add,
                      icon: const Icon(Icons.add),
                      label: const Text('Aggiungi'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _items.length < 2 ? null : _merge,
                      icon: const Icon(Icons.merge_type),
                      label: const Text('Unisci'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Uint8List _mergeAll((List<Uint8List>, List<String>) a) => mergePdfs(a.$1, a.$2);
