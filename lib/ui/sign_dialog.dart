import 'dart:typed_data';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:pdf_document/pdf_document.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';

import '../services/android.dart';
import '../services/cie_identity.dart';
import '../services/files.dart';
import '../services/pkcs12.dart';
import 'cie_sheet.dart';
import 'common.dart';

/// Cosa serve per firmare: identità (chiave + certificati) e dati visibili.
class SignOptions {
  const SignOptions(this.identity, {this.reason, this.location});
  final PdfDigitalSignatureIdentity identity;
  final String? reason;
  final String? location;
}

/// Certificato caricato in questa sessione dell'app: resta solo in memoria,
/// così per firmare più documenti la password si inserisce una volta sola.
class _Loaded {
  _Loaded(this.identity, this.fileName);
  final PdfDigitalSignatureIdentity identity;
  final String fileName;
}

_Loaded? _session;

String _date(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

/// Costruisce l'identità da un file .p12/.pfx.
Future<PdfDigitalSignatureIdentity> loadIdentity(Uint8List p12, String password) async {
  final contents = await compute(parsePkcs12Args, (p12, password));
  PdfSignatureIdentityException? last;
  // Un file può contenere più chiavi: si usa quella che ha un certificato.
  for (final key in contents.privateKeys) {
    try {
      return PdfDigitalSignatureIdentity.fromFiles(
        privateKey: key,
        certificates: contents.certificates,
      );
    } on PdfSignatureIdentityException catch (e) {
      last = e;
    }
  }
  throw switch (last?.code) {
    PdfSignatureIdentityError.keyNotRsa => const FormatException(
        'Il certificato usa una chiave non RSA (es. ECDSA): non ancora supportata'),
    PdfSignatureIdentityError.keyCertificateMismatch =>
      const FormatException('La chiave privata non corrisponde a nessun certificato del file'),
    _ => FormatException(last?.message ?? 'Certificato non valido'),
  };
}

Future<SignOptions?> showSignDialog(BuildContext context) => showModalBottomSheet<SignOptions>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _SignSheet(context),
    );

class _SignSheet extends StatefulWidget {
  const _SignSheet(this.page);

  /// La pagina che resta aperta sotto, da cui mostrare la finestra della CIE.
  final BuildContext page;

  @override
  State<_SignSheet> createState() => _SignSheetState();
}

class _SignSheetState extends State<_SignSheet> {
  final _password = TextEditingController();
  final _reason = TextEditingController();
  final _location = TextEditingController();
  PickedFile? _file;
  _Loaded? _loaded = _session;
  String? _error;
  bool _busy = false;
  bool _obscure = true;
  bool _cie = false;
  NfcState _nfc = NfcState.missing;

  @override
  void initState() {
    super.initState();
    Android.nfcState().then((s) {
      if (mounted) setState(() => _nfc = s);
    });
  }

  @override
  void dispose() {
    _password.dispose();
    _reason.dispose();
    _location.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    try {
      final f = await Files.pickOne(['p12', 'pfx']);
      if (f == null || !mounted) return;
      setState(() {
        _file = f;
        _loaded = null;
        _error = null;
      });
    } catch (e) {
      setState(() => _error = 'Impossibile leggere il file: ${describeError(e)}');
    }
  }

  Future<void> _load() async {
    final f = _file;
    if (f == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final identity = await loadIdentity(f.bytes, _password.text);
      _session = _Loaded(identity, f.name);
      if (mounted) setState(() => _loaded = _session);
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _sign() {
    final PdfDigitalSignatureIdentity identity;
    if (_cie) {
      final page = widget.page;
      identity = CieIdentity((job) async => page.mounted ? showCieSheet(page, job) : null);
    } else if (_loaded case final loaded?) {
      identity = loaded.identity;
    } else {
      return;
    }
    Navigator.pop(
      context,
      SignOptions(
        identity,
        reason: _reason.text.trim().isEmpty ? null : _reason.text.trim(),
        location: _location.text.trim().isEmpty ? null : _location.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final loaded = _loaded;
    final now = DateTime.now();

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Firma digitale', style: text.titleLarge),
              const SizedBox(height: 4),
              Text(
                'Firma PAdES con la carta d\'identità elettronica o con un certificato '
                '.p12 / .pfx. PIN, password e certificato non vengono salvati.',
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              if (_cie)
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    leading: Icon(Icons.contactless_outlined, color: scheme.primary),
                    title: const Text('Carta d\'identità elettronica'),
                    subtitle: const Text('Firma elettronica avanzata (FEA), con NFC e PIN'),
                    trailing: TextButton(
                      onPressed: () => setState(() => _cie = false),
                      child: const Text('Cambia'),
                    ),
                  ),
                )
              else if (loaded == null) ...[
                FilledButton.tonalIcon(
                  onPressed: _busy || _nfc == NfcState.missing
                      ? null
                      : () => setState(() => _cie = true),
                  icon: const Icon(Icons.contactless_outlined),
                  label: Text(_nfc == NfcState.missing
                      ? 'CIE: questo telefono non ha l\'NFC'
                      : 'Carta d\'identità elettronica (CIE)'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _pick,
                  icon: const Icon(Icons.badge_outlined),
                  label: Text(_file?.name ?? 'Scegli certificato .p12 / .pfx',
                      overflow: TextOverflow.ellipsis),
                ),
                if (_file != null) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _password,
                    obscureText: _obscure,
                    autofocus: true,
                    enabled: !_busy,
                    onSubmitted: (_) => _load(),
                    decoration: InputDecoration(
                      labelText: 'Password del certificato',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: _busy ? null : _load,
                    child: _busy
                        ? const SizedBox(
                            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Apri certificato'),
                  ),
                ],
              ] else
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    leading: Icon(
                      loaded.identity.validUntil.isBefore(now) ? Icons.warning_amber : Icons.verified_user,
                      color: loaded.identity.validUntil.isBefore(now) ? scheme.error : scheme.primary,
                    ),
                    title: Text(loaded.identity.signerName ?? loaded.fileName),
                    subtitle: Text(
                      loaded.identity.validUntil.isBefore(now)
                          ? 'SCADUTO il ${_date(loaded.identity.validUntil)}: la firma non sarà valida'
                          : 'Valido fino al ${_date(loaded.identity.validUntil)}',
                    ),
                    trailing: TextButton(
                      onPressed: () => setState(() {
                        _loaded = null;
                        _session = null;
                        _file = null;
                        _password.clear();
                      }),
                      child: const Text('Cambia'),
                    ),
                  ),
                ),
              if (_cie || loaded != null) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _reason,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Motivo (facoltativo)',
                    hintText: 'es. Approvazione',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _location,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Luogo (facoltativo)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _sign,
                  icon: const Icon(Icons.draw),
                  label: const Text('Firma'),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: scheme.error)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Aspetto del riquadro di firma, con le etichette in italiano.
PdfSignatureAppearance italianAppearance(int page, PdfRect rect) => PdfSignatureAppearance(
      page: page,
      rect: rect,
      signedByLabel: 'Firmato digitalmente da',
      dateLabel: 'Data:',
      reasonLabel: 'Motivo:',
      locationLabel: 'Luogo:',
    );
