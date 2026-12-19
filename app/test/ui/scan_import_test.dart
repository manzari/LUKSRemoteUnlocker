import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:luks_remote_unlocker/data/host_repository.dart';
import 'package:luks_remote_unlocker/data/key_repository.dart';
import 'package:luks_remote_unlocker/data/secret_repository.dart';
import 'package:luks_remote_unlocker/scan/qr_camera.dart';
import 'package:luks_remote_unlocker/ui/scan/qr_scan_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:unlock_core/unlock_core.dart';

import '../support/harness.dart';

Future<void> openKeyImport(WidgetTester tester) async {
  await openTab(tester, 'Credentials');
  await tester.tap(find.text('Add key'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Import existing key'));
  await tester.pumpAndSettle();
}

Future<void> openAddPassphrase(WidgetTester tester) async {
  await openTab(tester, 'Credentials');
  await tester.tap(find.text('Add passphrase'));
  await tester.pumpAndSettle();
}

/// Holds a code in front of the fake camera and lets the scanner read it.
Future<void> show(WidgetTester tester, TestApp app, List<int> content) async {
  app.camera.show(Uint8List.fromList(content));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('key import: a scanned key is stored; other codes are refused '
      'and the scanner closes after the first key', (tester) async {
    final app = await pumpApp(tester);
    final key = const SshKeyService().generateEd25519(comment: 'server');
    await openKeyImport(tester);
    await tester.enterText(find.byKey(const ValueKey('key-label')), 'phone');
    await tester.tap(find.byKey(const ValueKey('key-scan')));
    await tester.pumpAndSettle();
    expect(find.byType(QrScanScreen<Uint8List>), findsOneWidget);
    expect(find.byKey(const ValueKey('fake-preview')), findsOneWidget);
    expect(find.textContaining('QR code of the private key'), findsOneWidget);

    app.camera.showNothing();
    await tester.pumpAndSettle();
    expect(find.byType(QrScanScreen<Uint8List>), findsOneWidget);

    await show(tester, app, utf8.encode('FAKE passphrase, not a key'));
    expect(find.text('This code does not hold a private key.'), findsOneWidget);
    expect(app.camera.isOpen, isTrue);

    await show(tester, app, key.privateKeyPem);
    expect(find.byType(QrScanScreen<Uint8List>), findsNothing);
    expect(app.camera.isOpen, isFalse);
    expect(app.camera.closed, 1);
    expect(find.text('Scanned from a QR code'), findsOneWidget);
    final paste = tester.widget<TextFormField>(
      find.byKey(const ValueKey('key-paste')),
    );
    expect(paste.controller!.text, isEmpty);
    expect(paste.enabled, isFalse);

    await tester.tap(find.widgetWithText(FilledButton, 'Import'));
    await tester.pumpAndSettle();
    expect(find.text(key.fingerprint), findsOneWidget);
    final keys = KeyRepository(app.db, HostRepository(app.db));
    final stored = (await keys.all()).single;
    expect(stored.label, 'phone');
    expect(stored.fingerprint, key.fingerprint);
    expect(stored.publicLine, key.publicLine);
  });

  testWidgets('key import: a scanned key with a passphrase asks for it, and '
      'a scan can be forgotten', (tester) async {
    final app = await pumpApp(tester);
    await openKeyImport(tester);
    await tester.enterText(find.byKey(const ValueKey('key-label')), 'old');
    await tester.tap(find.byKey(const ValueKey('key-scan')));
    await tester.pumpAndSettle();
    await show(
      tester,
      app,
      utf8.encode(fixture('id_ed25519_fake_encrypted')),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Import'));
    await tester.pumpAndSettle();
    expect(find.text('The key is protected by a passphrase.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('key-passphrase')),
      'FAKE-key-passphrase',
    );
    await tester.tap(find.byTooltip('Forget scanned key'));
    await tester.pumpAndSettle();
    expect(find.text('or paste below'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Import'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a key file or paste a key.'), findsOneWidget);
  });

  testWidgets('passphrase: the scanned text is stored without its trailing '
      'line break, and is never shown in the form', (tester) async {
    final app = await pumpApp(tester);
    final secrets = SecretRepository(app.db, HostRepository(app.db));
    final key = const SshKeyService().generateEd25519();
    await openAddPassphrase(tester);
    await tester.enterText(
      find.byKey(const ValueKey('secret-label')),
      'root disk',
    );
    await tester.tap(find.byKey(const ValueKey('secret-scan')));
    await tester.pumpAndSettle();

    await show(tester, app, key.privateKeyPem);
    expect(
      find.text('This code holds an SSH private key, not a passphrase.'),
      findsOneWidget,
    );
    await show(tester, app, utf8.encode('\n'));
    expect(find.text('This code is empty.'), findsOneWidget);

    await show(tester, app, utf8.encode('$fakePassphraseText\n'));
    expect(find.byType(QrScanScreen<Uint8List>), findsNothing);
    expect(find.byKey(const ValueKey('secret-scanned')), findsOneWidget);
    expect(find.byKey(const ValueKey('new-password')), findsNothing);
    expect(find.textContaining('FAKE luks'), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    final stored = (await secrets.all()).single;
    expect(stored.label, 'root disk');
    expect(
      await secrets.reveal(app.vault.unlockedVault!, stored.id),
      bytesOf(fakePassphraseText),
    );
  });

  testWidgets('passphrase: a scan replaces an existing passphrase, and a '
      'forgotten scan brings the fields back', (tester) async {
    final app = await pumpApp(tester);
    final secrets = SecretRepository(app.db, HostRepository(app.db));
    final s = await secrets.add(
      app.vault.unlockedVault!,
      label: 'data disk',
      passphrase: bytesOf('FAKE-old'),
    );
    await openTab(tester, 'Credentials');
    await tester.tap(find.text('data disk'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('secret-scan')));
    await tester.pumpAndSettle();
    await show(tester, app, utf8.encode('FAKE-scanned first'));
    await tester.tap(find.byTooltip('Forget scanned passphrase'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('new-password')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('secret-scan')));
    await tester.pumpAndSettle();
    await show(tester, app, utf8.encode('FAKE-scanned second'));
    await tester.tap(find.widgetWithText(FilledButton, 'Replace'));
    await tester.pumpAndSettle();
    expect(
      await secrets.reveal(app.vault.unlockedVault!, s.id),
      bytesOf('FAKE-scanned second'),
    );
  });

  testWidgets('without the camera permission the scanner says so and the '
      'form still takes a pasted key', (tester) async {
    final app = await pumpApp(tester);
    app.camera.openError = const QrCameraException(
      'The app is not allowed to use the camera.',
    );
    final key = const SshKeyService().generateEd25519();
    await openKeyImport(tester);
    await tester.tap(find.byKey(const ValueKey('key-scan')));
    await tester.pumpAndSettle();
    expect(
      find.text('The app is not allowed to use the camera.'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(OutlinedButton, 'Close'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('key-label')), 'pasted');
    await tester.enterText(
      find.byKey(const ValueKey('key-paste')),
      utf8.decode(key.privateKeyPem),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Import'));
    await tester.pumpAndSettle();
    expect(find.text(key.fingerprint), findsOneWidget);
  });

  testWidgets('where the app has no scanner, the forms offer none', (
    tester,
  ) async {
    final app = await pumpApp(tester);
    app.camera.available = false;
    await openKeyImport(tester);
    expect(find.text('Choose file'), findsOneWidget);
    expect(find.byKey(const ValueKey('key-scan')), findsNothing);
    Navigator.of(tester.element(find.text('Choose file'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add passphrase'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('new-password')), findsOneWidget);
    expect(find.byKey(const ValueKey('secret-scan')), findsNothing);
  });

  testWidgets('the scanner releases the camera in the background and takes '
      'it again on return', (tester) async {
    final app = await pumpApp(tester);
    await openAddPassphrase(tester);
    await tester.tap(find.byKey(const ValueKey('secret-scan')));
    await tester.pumpAndSettle();
    expect(app.camera.opened, 1);
    // A paused binding draws no frames, which would hang the teardown.
    addTearDown(() {
      for (final state in const [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    });

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(app.camera.isOpen, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(app.camera.isOpen, isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(app.camera.opened, 2);
    await show(tester, app, utf8.encode('FAKE after resume'));
    expect(find.byKey(const ValueKey('secret-scanned')), findsOneWidget);
  });
}
