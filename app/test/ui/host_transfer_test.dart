import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:luks_remote_unlocker/data/host_repository.dart';
import 'package:luks_remote_unlocker/data/key_repository.dart';
import 'package:luks_remote_unlocker/data/secret_repository.dart';
import 'package:luks_remote_unlocker/scan/qr_decoder.dart';
import 'package:luks_remote_unlocker/services/host_transfer.dart';
import 'package:luks_remote_unlocker/ui/hosts/host_send_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:unlock_core/unlock_core.dart';

import '../support/fake_camera.dart';
import '../support/harness.dart';

void main() {
  test('transfer codes: any order, through real QR codes; a foreign or '
      'damaged code does not get in', () {
    final random = Random(7);
    final payload = Uint8List.fromList([
      for (var i = 0; i < 2000; i++) random.nextInt(256),
    ]);
    final codes = transferCodes(payload);
    expect(codes.length, greaterThan(2));
    expect(codes.every((c) => c.length <= transferChunkBytes + 11), isTrue);

    final assembler = TransferAssembler();
    final other = transferCodes(utf8.encode('FAKE other transfer'));
    for (final code in codes.reversed.skip(1)) {
      final scanned = decodeQr(qrFrame(code))!;
      expect(isTransferCode(scanned), isTrue);
      expect(assembler.add(scanned), TransferCodeResult.added);
    }
    expect(assembler.missing, [codes.length]);
    expect(assembler.add(codes.first), TransferCodeResult.known);
    expect(assembler.add(other.single), TransferCodeResult.otherTransfer);
    expect(assembler.add(codes.last), TransferCodeResult.complete);
    expect(assembler.payload(), payload);

    final damaged = TransferAssembler();
    for (final code in codes) {
      final copy = Uint8List.fromList(code);
      if (identical(code, codes[1])) copy[40] ^= 0xff;
      damaged.add(copy);
    }
    expect(damaged.payload, throwsFormatException);
    expect(isTransferCode(utf8.encode('{"format":"x"}')), isFalse);
  });

  testWidgets('a host is sent after a fresh unlock and a warning, and '
      'received with its key and passphrases', (tester) async {
    final app = await pumpApp(tester);
    final hosts = HostRepository(app.db);
    final keys = KeyRepository(app.db, hosts);
    final secrets = SecretRepository(app.db, hosts);
    final vault = app.vault.unlockedVault!;
    final sshKey = const SshKeyService().generateEd25519(comment: 'phone');
    final key = await keys.add(vault, sshKey, label: 'phone key');
    final root = await secrets.add(
      vault,
      label: 'root disk',
      passphrase: bytesOf(fakePassphraseText),
    );
    final data = await secrets.add(
      vault,
      label: 'data disk',
      passphrase: bytesOf('FAKE-data-passphrase'),
    );
    final pin = HostKey(
      'ssh-ed25519',
      'SHA256:${'A' * 43}',
    );
    await hosts.save(
      Host(
        id: 'h1',
        name: 'alpha',
        preboot: [const Endpoint('192.0.2.10', 2222)],
        keyId: key.id,
        secretId: root.id,
        diskOverrides: {'data_crypt': data.id},
        prebootKey: pin,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('alpha'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Send to another device'));
    await tester.pumpAndSettle();
    await unlockViaDialog(tester);
    expect(find.textContaining('unprotected'), findsOneWidget);
    expect(find.byType(HostSendScreen), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Show the codes'));
    await tester.pumpAndSettle();

    final screen = tester.widget<HostSendScreen>(find.byType(HostSendScreen));
    final codes = [for (final c in screen.codes) Uint8List.fromList(c)];
    expect(find.text('Code 1 of ${codes.length}'), findsOneWidget);
    Navigator.of(tester.element(find.byType(HostSendScreen))).pop();
    await tester.pumpAndSettle();
    expect(screen.codes.every((c) => c.every((b) => b == 0)), isTrue);
    Navigator.of(tester.element(find.text('Edit host'))).pop();
    await tester.pumpAndSettle();

    // The same database now plays the other device: it has none of it.
    await hosts.delete('h1');
    await keys.delete(vault, key.id);
    await secrets.delete(vault, root.id);
    await secrets.delete(vault, data.id);
    await secrets.add(
      vault,
      label: 'Data Disk',
      passphrase: bytesOf('FAKE-unrelated'),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add host'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('host-scan')));
    await tester.pumpAndSettle();
    for (final code in codes.reversed) {
      app.camera.show(code);
      await tester.pumpAndSettle();
    }
    expect(find.text('Import "alpha"?'), findsOneWidget);
    expect(find.text('Stored as "phone key"'), findsOneWidget);
    expect(
      find.text('Stored as "data disk (imported)", because "data disk" is taken'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('receive-import')));
    await tester.pumpAndSettle();

    final host = (await hosts.all()).single;
    expect(host.name, 'alpha');
    expect(host.prebootKey, pin);
    final storedKey = (await keys.all()).single;
    expect(storedKey.fingerprint, sshKey.fingerprint);
    expect(host.keyId, storedKey.id);
    expect(
      await secrets.reveal(vault, host.secretId!),
      bytesOf(fakePassphraseText),
    );
    expect(
      await secrets.reveal(vault, host.diskOverrides['data_crypt']!),
      bytesOf('FAKE-data-passphrase'),
    );
  });
}
