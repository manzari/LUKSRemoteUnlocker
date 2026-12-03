import 'package:flutter_test/flutter_test.dart';
import 'package:luks_remote_unlocker/data/host_repository.dart';
import 'package:luks_remote_unlocker/data/key_repository.dart';
import 'package:luks_remote_unlocker/data/secret_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:unlock_core/unlock_core.dart';

import '../support/fake_network.dart';
import '../support/harness.dart';
import 'run_ui_test.dart'
    show
        enterVaultPassword,
        finished,
        inCard,
        pumpFrames,
        pumpRunApp,
        pumpUntil,
        seed;

/// The Android back button; false when the app leaves it to the system, which exits.
Future<bool> systemBack(WidgetTester tester) async {
  final handled = await tester.binding.handlePopRoute();
  await pumpFrames(tester);
  return handled;
}

Finder doneStep(int number) => find.descendant(
  of: find.byKey(ValueKey('start-step-$number')),
  matching: find.byIcon(Icons.check_circle),
);

void main() {
  testWidgets('back returns to the Hosts tab first and exits from there', (
    tester,
  ) async {
    await pumpApp(tester);
    await openTab(tester, 'Settings');
    expect(find.text('Reset vault'), findsOneWidget);

    expect(await systemBack(tester), isTrue);
    expect(find.text('Reset vault'), findsNothing);
    expect(find.text('Getting started'), findsOneWidget);

    expect(await systemBack(tester), isFalse);
  });

  testWidgets('during a run, back on the Hosts tab asks before leaving and '
      'keeps the run', (tester) async {
    final a = FakeTarget('alpha')..present = false;
    final app = await pumpRunApp(tester, FakeNetwork([a]));
    await seed(app, [a], pins: {'alpha': a.prebootKey});
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Unlock alpha'));
    await enterVaultPassword(tester);
    await pumpUntil(tester, inCard('alpha', find.text('Waiting for pre-boot')));

    expect(await systemBack(tester), isTrue);
    expect(find.text('Unlocking: alpha'), findsOneWidget);
    expect(find.text('Leave while unlocking?'), findsNothing);

    expect(await systemBack(tester), isTrue);
    expect(find.text('Leave while unlocking?'), findsOneWidget);
    await tester.tap(find.text('Stay'));
    await pumpFrames(tester);
    expect(app.services.backgrounded, 0);

    expect(await systemBack(tester), isTrue);
    await tester.tap(find.text('Leave'));
    await pumpFrames(tester);
    expect(app.services.backgrounded, 1);
    expect(find.text('Unlocking: alpha'), findsOneWidget);

    await tester.tap(find.text('Unlocking: alpha'));
    await pumpUntil(tester, find.byKey(const ValueKey('cancel-run')));
    await tester.tap(find.byKey(const ValueKey('cancel-run')));
    await pumpUntil(tester, finished);
    expect(await systemBack(tester), isTrue);
    expect(await systemBack(tester), isFalse);
    expect(find.text('Leave while unlocking?'), findsNothing);
    expect(app.services.backgrounded, 1);
  });

  testWidgets('the checklist leads through the setup, ticks what is there and '
      'gives way to the first host', (tester) async {
    final app = await pumpApp(tester);
    expect(find.text('Getting started'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsNothing);

    await tester.tap(find.text('Prepare the server'));
    await tester.pumpAndSettle();
    expect(find.text('1. Dropbear in the initramfs'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add an SSH key'));
    await tester.pumpAndSettle();
    expect(find.text('Generate Ed25519 key'), findsOneWidget);
    expect(find.text('Import existing key'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add the disk passphrase'));
    await tester.pumpAndSettle();
    expect(find.text('Add passphrase'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add the host'));
    await tester.pumpAndSettle();
    expect(find.text('New host'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    final vault = app.vault.unlockedVault!;
    final hosts = HostRepository(app.db);
    final key = await KeyRepository(
      app.db,
      hosts,
    ).add(vault, const SshKeyService().generateEd25519(), label: 'k');
    await tester.pumpAndSettle();
    expect(doneStep(2), findsOneWidget);
    expect(doneStep(3), findsNothing);
    await tester.tap(find.text('Add an SSH key'));
    await tester.pumpAndSettle();
    expect(find.text('Generate Ed25519 key'), findsNothing);

    final secret = await SecretRepository(
      app.db,
      hosts,
    ).add(vault, label: 's', passphrase: bytesOf(fakePassphraseText));
    await tester.pumpAndSettle();
    expect(doneStep(3), findsOneWidget);

    await hosts.save(
      Host(
        id: 'id-alpha',
        name: 'alpha',
        preboot: [FakeTarget('alpha').preboot],
        keyId: key.id,
        secretId: secret.id,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Getting started'), findsNothing);
    expect(find.byKey(const ValueKey('host-id-alpha')), findsOneWidget);
  });
}
