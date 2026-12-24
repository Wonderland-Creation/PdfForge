import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/android.dart';
import '../services/cie_card.dart';
import '../services/cie_identity.dart';
import 'common.dart';

/// Chiede il PIN, aspetta la carta sul retro del telefono ed esegue [job].
/// Null se l'utente chiude la finestra.
Future<Uint8List?> showCieSheet(BuildContext context, CieJob job) => showModalBottomSheet<Uint8List>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => _CieSheet(job),
    );

/// Tentativi rimasti dopo l'ultimo PIN errato, finché l'app resta aperta.
int? _attemptsLeft;

enum _Step { pin, waiting, working, blocked }

class _CieSheet extends StatefulWidget {
  const _CieSheet(this.job);
  final CieJob job;

  @override
  State<_CieSheet> createState() => _CieSheetState();
}

class _CieSheetState extends State<_CieSheet> with WidgetsBindingObserver {
  final _pin = TextEditingController();
  _Step _step = _Step.pin;
  String _progress = '';
  String? _error;
  bool _hidden = true;
  bool _sure = false; // conferma per l'ultimo tentativo
  bool _nfcOff = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkNfc();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Android.stopReader();
    _pin.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkNfc();
  }

  Future<void> _checkNfc() async {
    final off = await Android.nfcState() != NfcState.on;
    if (mounted) setState(() => _nfcOff = off);
  }

  bool get _last => _attemptsLeft == 1;
  bool get _canGo => _pin.text.length == 8 && (!_last || _sure) && !_nfcOff;

  Future<void> _wait() async {
    if (!_canGo) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _step = _Step.waiting;
      _error = null;
    });
    try {
      await Android.startReader(_onCard);
    } catch (e) {
      if (mounted) {
        setState(() {
          _step = _Step.pin;
          _error = 'L\'NFC non risponde: controlla che sia acceso';
        });
      }
    }
  }

  Future<void> _onCard(CardEvent event) async {
    if (!mounted || _step != _Step.waiting) return;
    if (event == CardEvent.notCie) {
      setState(() => _error = 'Questa carta non è una carta d\'identità elettronica');
      return;
    }
    if (event == CardEvent.lost) {
      setState(() => _error = 'Contatto perso: riappoggia la carta e tienila ferma');
      return;
    }
    void show(String text) {
      if (mounted) setState(() => _progress = text);
    }

    setState(() {
      _step = _Step.working;
      _error = null;
    });
    try {
      final card = CieCard(Android.transceive);
      show('Leggo la carta…');
      await card.open();
      show('Controllo il PIN…');
      await card.verifyPin(_pin.text);
      _attemptsLeft = null;
      show('Leggo il certificato…');
      final certificate = await card.readCertificate();
      show('Firmo il documento…');
      final signed = await widget.job(card, certificate);
      HapticFeedback.mediumImpact();
      if (mounted) Navigator.pop(context, signed);
    } on CardLostException {
      _back(_Step.waiting, 'Contatto perso: riappoggia la carta e tienila ferma');
    } on CieException catch (e) {
      switch (e.error) {
        case CieError.wrongPin:
          _attemptsLeft = e.attempts;
          _pin.clear();
          _sure = false;
          await Android.stopReader();
          _back(_Step.pin, '$e');
        case CieError.blocked:
          await Android.stopReader();
          _back(_Step.blocked, '$e');
        case CieError.notCie || CieError.protocol:
          _back(_Step.waiting, '$e. Allontana la carta e riappoggiala.');
      }
    } catch (e) {
      _back(_Step.waiting,
          'Firma non riuscita: ${describeError(e)}. Allontana la carta e riappoggiala.');
    }
  }

  void _back(_Step step, String error) {
    HapticFeedback.heavyImpact();
    if (!mounted) return;
    setState(() {
      _step = step;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Firma con la CIE', style: text.titleLarge),
              const SizedBox(height: 12),
              ...switch (_step) {
                _Step.pin => _pinStep(scheme),
                _Step.waiting => _cardStep(
                    const Icon(Icons.contactless_outlined, size: 72),
                    'Appoggia la carta sul retro del telefono e tienila ferma',
                    'Di solito il lettore è vicino alla fotocamera. Togli la cover se non la trova.'),
                _Step.working => _cardStep(
                    const SizedBox(
                        width: 56, height: 56, child: CircularProgressIndicator(strokeWidth: 5)),
                    _progress,
                    'Non muovere la carta.'),
                _Step.blocked => const [],
              },
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: scheme.error)),
              ],
              const SizedBox(height: 16),
              if (_step == _Step.pin)
                FilledButton(onPressed: _canGo ? _wait : null, child: const Text('Continua')),
              if (_step != _Step.working)
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(_step == _Step.blocked ? 'Chiudi' : 'Annulla')),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _pinStep(ColorScheme scheme) => [
        const Text('Scrivi il PIN completo di 8 cifre: le prime 4 sono nella ricevuta del Comune, '
            'le altre 4 nella lettera arrivata con la carta. Dopo 3 PIN errati la carta si blocca.'),
        const SizedBox(height: 16),
        TextField(
          controller: _pin,
          autofocus: true,
          obscureText: _hidden,
          enableSuggestions: false,
          autocorrect: false,
          keyboardType: TextInputType.number,
          maxLength: 8,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _wait(),
          decoration: InputDecoration(
            labelText: 'PIN della CIE',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              tooltip: _hidden ? 'Mostra' : 'Nascondi',
              icon: Icon(_hidden ? Icons.visibility : Icons.visibility_off),
              onPressed: () => setState(() => _hidden = !_hidden),
            ),
          ),
        ),
        if (_last)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _sure,
            onChanged: (v) => setState(() => _sure = v ?? false),
            title: const Text('Sono sicuro del PIN'),
            subtitle: const Text('È l\'ultimo tentativo: se è sbagliato serve il PUK.'),
          ),
        if (_nfcOff)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.nfc, color: scheme.error),
            title: const Text('L\'NFC è spento'),
            trailing: TextButton(
                onPressed: Android.nfcSettings, child: const Text('Accendi')),
          ),
      ];

  List<Widget> _cardStep(Widget icon, String title, String hint) => [
        const SizedBox(height: 16),
        Center(child: icon),
        const SizedBox(height: 20),
        Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(hint, textAlign: TextAlign.center),
      ];
}
