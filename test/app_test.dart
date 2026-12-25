// L'app vera, con la parte Android sostituita da una finta: apertura con
// password, bozze, salvataggio sull'originale e firma con la CIE simulata.
// Lascia le schermate in build/schermate, per guardarle dopo la prova.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_document/pdf_document.dart';
import 'package:pdfforge/main.dart';
import 'package:pdfforge/services/drafts.dart';
import 'package:pdfforge/ui/cie_sheet.dart';

import 'support/sim_cie.dart';
import 'support/test_key.dart';

const _channel = MethodChannel('pdfforge/android');

/// Quello che farebbe il telefono.
class _Phone {
  _Phone(this.tester, this.drafts);
  final WidgetTester tester;
  final Directory drafts;
  final calls = <String>[];
  Map<String, Object?>? toOpen;
  Map<String, Object?> defaultApp = {'state': 'none', 'app': null, 'hidden': false};
  bool writeFails = false;
  Uint8List? written, created;
  String? createdName;
  SimCie? card;

  /// La carta si stacca subito dopo aver contato un PIN errato, prima di rispondere.
  bool loseOnWrongPin = false;
  final held = <String>{};

  Future<Object?> handle(MethodCall call) async {
    if (call.method != 'transceive') calls.add(call.method);
    final a = call.arguments;
    switch (call.method) {
      case 'take':
        return <Object?>[];
      case 'openPdf':
        return toOpen;
      case 'createPdf':
        created = (a as Map)['bytes'] as Uint8List;
        createdName = a['name'] as String;
        return {'name': createdName, 'uri': 'content://nuovo', 'writable': true};
      case 'write':
        if (writeFails) throw PlatformException(code: 'failed', message: 'disco pieno');
        written = (a as Map)['bytes'] as Uint8List;
        return null;
      case 'writable':
        return true;
      case 'draftsDir':
        return drafts.path;
      case 'hold':
        held.add(a as String);
        return null;
      case 'unhold':
        held.remove(a);
        return null;
      case 'held':
        return held.toList();
      case 'defaultApp':
        return defaultApp;
      case 'nfcState':
        return 'on';
      case 'transceive':
        final before = card!.attempts;
        final answer = card!.transceive(a as Uint8List);
        if (loseOnWrongPin && card!.attempts < before) {
          loseOnWrongPin = false;
          throw PlatformException(code: 'lost');
        }
        return answer;
      default:
        return null;
    }
  }

  Future<void> tap(String event) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name, _channel.codec.encodeMethodCall(MethodCall('card', event)), (_) {});
}

Uint8List _file(String name) => File('test/dati/$name').readAsBytesSync();

void main() {
  final fixture = File('test/fixtures/cie.der').existsSync();
  final shots = Directory('build/schermate')..createSync(recursive: true);

  setUpAll(() async {
    // Senza questi caratteri le schermate avrebbero solo rettangoli.
    final fonts = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    for (final (family, file) in [
      ('Roboto', 'Roboto-Regular.ttf'),
      ('MaterialIcons', 'MaterialIcons-Regular.otf'),
    ]) {
      final f = File('$fonts/$file');
      if (f.existsSync()) {
        await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync()))))
            .load();
      }
    }
  });

  late Directory drafts;
  setUp(() {
    drafts = Directory.systemTemp.createTempSync('bozze');
    Drafts.forgetFolder();
    CieAttempts.forget();
  });

  Future<_Phone> start(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final phone = _Phone(tester, drafts);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, phone.handle);
    await tester.pumpWidget(const RepaintBoundary(child: PdfForgeApp()));
    return phone;
  }

  /// Lascia lavorare isolate e file finché [done] non è vero.
  Future<void> until(WidgetTester tester, bool Function() done, String what) async {
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
      if (done()) return;
    }
    fail('non succede: $what');
  }

  /// Aspetta la fine delle animazioni (l'editor ne ha di continue).
  Future<void> rest(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  bool shown(Object what) => switch (what) {
        final String s => find.textContaining(s).evaluate().isNotEmpty,
        final Type t => find.byType(t).evaluate().isNotEmpty,
        _ => false,
      };

  Future<void> shot(WidgetTester tester, String name) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 120));
    }
    final box = tester.renderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary).first);
    await tester.runAsync(() async {
      final image = await box.toImage(pixelRatio: 1.5);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${shots.path}/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<void> open(WidgetTester tester, _Phone phone, String file, {bool writable = true}) async {
    phone.toOpen = {
      'name': file,
      'bytes': _file(file),
      'uri': 'content://originale',
      'writable': writable,
    };
    await tester.tap(find.text('Apri PDF'));
  }

  PdfEditorView editor(WidgetTester tester) => tester.widget(find.byType(PdfEditorView));

  testWidgets('apre un PDF con password, tiene la bozza e salva sull\'originale', (tester) async {
    final phone = await start(tester);
    await until(tester, () => shown('Apri sempre i PDF con PDFForge?'), 'riquadro app predefinita');
    await shot(tester, '1_home');

    await open(tester, phone, 'protetto.pdf');
    await until(tester, () => shown('PDF protetto'), 'richiesta password');
    await tester.enterText(find.byType(TextField), 'sbagliata');
    await tester.tap(find.text('Apri'));
    await until(tester, () => shown('Password errata'), 'password errata');
    await shot(tester, '2_password');
    await tester.enterText(find.byType(TextField), 'segreta');
    await tester.tap(find.text('Apri'));
    await until(tester, () => shown(PdfEditorView), 'editor');

    // una modifica
    final session = editor(tester).controller!;
    session.rotatePages([0], 90);
    await until(tester, () => shown('• protetto.pdf'), 'segno di modifica');
    await until(tester, () => drafts.listSync().length == 2, 'bozza sul telefono');
    final draft = drafts.listSync().whereType<File>().firstWhere((f) => f.path.endsWith('.pdf'));
    expect(PdfDocument.open(draft.readAsBytesSync(), password: 'segreta').page(0).rotation, 90);

    // scrittura fallita: la bozza resta
    phone.writeFails = true;
    editor(tester).onSave!(session.bytes);
    await until(tester, () => shown('Salvataggio non riuscito'), 'avviso');
    await tester.tap(find.text('Annulla'));
    await rest(tester);
    expect(drafts.listSync(), hasLength(2));

    phone.writeFails = false;
    editor(tester).onSave!(session.bytes);
    await until(tester, () => phone.written != null && drafts.listSync().isEmpty, 'salvataggio');
    expect(PdfDocument.open(phone.written!, password: 'segreta').page(0).rotation, 90);
    await until(tester, () => !shown('• protetto.pdf'), 'documento salvato');
    await tester.tap(find.byTooltip('Chiudi PDF'));
    await until(tester, () => phone.calls.contains('release'), 'permesso restituito');
  });

  testWidgets('la bozza rimasta si riprende e si può scartare', (tester) async {
    File('${drafts.path}/7.pdf').writeAsBytesSync(_file('contratto.pdf'));
    File('${drafts.path}/7.json').writeAsStringSync(jsonEncode({
      'name': 'Contratto pompe.pdf',
      'uri': 'content://originale',
      'savedAt': DateTime.now().toIso8601String(),
    }));
    final phone = await start(tester);
    phone.defaultApp = {'state': 'self', 'app': null, 'hidden': false};
    await until(tester, () => shown('Modifiche non salvate'), 'riquadro bozze');
    await shot(tester, '3_bozza');
    await tester.tap(find.text('Riprendi'));
    await until(tester, () => shown(PdfEditorView), 'editor');
    expect(find.text('• Contratto pompe.pdf'), findsOneWidget);
    await shot(tester, '4_editor');
    await tester.tap(find.byTooltip('Chiudi PDF'));
    await until(tester, () => shown('Chiudi senza salvare'), 'domanda');
    await tester.tap(find.text('Chiudi senza salvare'));
    await until(tester, () => drafts.listSync().isEmpty, 'bozza eliminata');
    await until(tester, () => !shown('Modifiche non salvate'), 'riquadro sparito');
  });

  testWidgets('firma con la CIE: PIN errato, contatto perso, poi firmato', (tester) async {
    final phone = await start(tester);
    final (n, d) = testKey();
    phone.card = SimCie(
        modulus: n, privateExponent: d, certificate: File('test/fixtures/cie.der').readAsBytesSync());
    await open(tester, phone, 'contratto.pdf');
    await until(tester, () => shown(PdfEditorView), 'editor');
    await rest(tester);
    await tester.tap(find.byTooltip('Esporta e strumenti'));
    await rest(tester);
    await tester.tap(find.text('Firma digitale').last);
    await until(tester, () => shown('(CIE)'), 'scelta della firma');
    await rest(tester);
    await shot(tester, '5_firma');
    await tester.tap(find.textContaining('(CIE)'));
    await rest(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Firma'));
    await until(tester, () => shown('PIN della CIE'), 'PIN');
    await rest(tester);

    Future<void> pin(String value) async {
      await tester.enterText(find.byType(TextField).last, value);
      await rest(tester);
      if (value == '11111111') await shot(tester, '6_pin');
      await tester.tap(find.text('Continua'));
      await until(tester, () => shown('Appoggia la carta'), 'attesa carta');
    }

    await pin('11111111');
    await shot(tester, '7_carta');
    await phone.tap('ready');
    await until(tester, () => shown('restano 2 tentativi'), 'PIN errato');
    await pin('12345678');
    await phone.tap('lost');
    await until(tester, () => shown('Contatto perso'), 'contatto perso');
    await phone.tap('ready');
    await until(tester, () => phone.created != null, 'PDF firmato');
    expect(phone.createdName, 'contratto_firmato.pdf');
    final signature = PdfSignature.of(PdfDocument.open(phone.created!)).single;
    expect(signature.validate().intact, isTrue);
    expect(signature.signerName, 'Mario Rossi');
    await shot(tester, '8_firmato');
    File('${shots.path}/firmato.pdf').writeAsBytesSync(phone.created!);
    expect(phone.calls, contains('nfcStop'));
  }, skip: !fixture);

  testWidgets('CIE: se il contatto cade sul PIN non lo rimanda, e l\'ultimo tentativo si ricorda',
      (tester) async {
    late _Phone phone;
    final (n, d) = testKey();
    final card = SimCie(
        modulus: n, privateExponent: d, certificate: File('test/fixtures/cie.der').readAsBytesSync());
    Future<void> toPin() async {
      phone = await start(tester);
      phone.card = card;
      await open(tester, phone, 'contratto.pdf');
      await until(tester, () => shown(PdfEditorView), 'editor');
      await rest(tester);
      await tester.tap(find.byTooltip('Esporta e strumenti'));
      await rest(tester);
      await tester.tap(find.text('Firma digitale').last);
      await until(tester, () => shown('(CIE)'), 'scelta della firma');
      await rest(tester);
      await tester.tap(find.textContaining('(CIE)'));
      await rest(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Firma'));
      await until(tester, () => shown('PIN della CIE'), 'PIN');
      await rest(tester);
    }

    Future<void> go([String? value]) async {
      if (value != null) await tester.enterText(find.byType(TextField).last, value);
      await rest(tester);
      await tester.tap(find.text('Continua'));
      await until(tester, () => shown('Appoggia la carta'), 'attesa carta');
      await phone.tap('ready');
    }

    await toPin();
    phone.loseOnWrongPin = true;
    await go('11111111');
    await until(tester, () => shown('Ricontrolla le cifre'), 'torna al PIN');
    await rest(tester);
    expect(card.attempts, 2);
    expect(find.text('11111111'), findsOneWidget); // in chiaro, da ricontrollare
    await shot(tester, '9_ricontrolla');
    await phone.tap('ready'); // carta riappoggiata: non deve partire niente
    await rest(tester);
    expect(card.attempts, 2);
    await go('22222222');
    await until(tester, () => shown('resta 1 solo tentativo'), 'ultimo tentativo');
    expect(card.attempts, 1);

    // app chiusa e riaperta
    await tester.pumpWidget(const SizedBox());
    await rest(tester);
    CieAttempts.forget();
    await toPin();
    await until(tester, () => shown('Sono sicuro del PIN'), 'conferma per l\'ultimo tentativo');
    await tester.enterText(find.byType(TextField).last, '12345678');
    await rest(tester);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Continua')).onPressed, isNull);
    await tester.tap(find.text('Sono sicuro del PIN'));
    await go();
    await until(tester, () => phone.created != null, 'PDF firmato');
    expect(CieAttempts.left, isNull);
    expect(File('${drafts.path}/tentativi_cie').existsSync(), isFalse);
  }, skip: !fixture);
}
