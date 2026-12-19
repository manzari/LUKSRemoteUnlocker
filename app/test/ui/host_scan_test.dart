import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:luks_remote_unlocker/data/host_repository.dart';
import 'package:luks_remote_unlocker/data/key_repository.dart';
import 'package:luks_remote_unlocker/data/secret_repository.dart';
import 'package:luks_remote_unlocker/scan/qr_decoder.dart';
import 'package:luks_remote_unlocker/services/config_file.dart';
import 'package:material_ui/material_ui.dart';
import 'package:unlock_core/unlock_core.dart';

import '../support/harness.dart';

Uint8List fixtureBytes(String name) =>
    File('test/fixtures/$name').readAsBytesSync();

/// A frame from `qrencode -t ASCII` output: two characters per module, `#` is dark.
LumaFrame asciiQrFrame(String art, {int scale = 4}) {
  final lines = const LineSplitter().convert(art);
  final modules = lines.first.length ~/ 2;
  final side = modules * scale;
  final bytes = Uint8List(side * lines.length * scale)
    ..fillRange(0, side * lines.length * scale, 0xf0);
  for (final (row, line) in lines.indexed) {
    for (var col = 0; col < modules; col++) {
      if (line[col * 2] != '#') continue;
      for (var dy = 0; dy < scale; dy++) {
        final start = (row * scale + dy) * side + col * scale;
        bytes.fillRange(start, start + scale, 0x10);
      }
    }
  }
  return LumaFrame(bytes: bytes, width: side, height: lines.length * scale);
}

void main() {
  test('the codes of the setup tool: qrencode output decodes to the host '
      'code, which names the key the tool made', () {
    final json = fixtureBytes('host_code_fake.json');
    expect(decodeQr(asciiQrFrame(fixture('host_code_fake.qr.txt'))), json);

    final code = decodeHostCode(json);
    expect(code.host.name, 'alpha');
    expect(code.host.preboot, [const Endpoint('192.0.2.10', 2222)]);
    expect(code.host.prebootKey!.type, 'ssh-ed25519');
    expect(code.passphrase, 'phone a');

    final key = const SshKeyService().importOpenSsh(
      fixtureBytes('setup_key_fake'),
    );
    expect(key.fingerprint, code.key!.fingerprint);
    expect(key.comment, 'phone a');
  });

  test('decodeHostCode refuses other codes with a readable message', () {
    String message(String text) {
      try {
        decodeHostCode(utf8.encode(text));
      } on FormatException catch (e) {
        return e.message;
      }
      return 'accepted';
    }

    expect(message('FAKE passphrase'), 'This code does not hold a host.');
    expect(
      message('{"format":"luks-remote-unlocker-config"}'),
      'This code does not hold a host.',
    );
    expect(
      message('{"format":"luks-remote-unlocker-host","version":2,"host":{}}'),
      contains('newer version'),
    );
    expect(
      message('{"format":"luks-remote-unlocker-host","version":1,"host":{}}'),
      startsWith('Not a valid host code'),
    );
  });

  testWidgets('New host: a scanned host code adds the host with its pin and '
      'links the key and the passphrase', (tester) async {
    final app = await pumpApp(tester);
    final hosts = HostRepository(app.db);
    final vault = app.vault.unlockedVault!;
    final key = await KeyRepository(app.db, hosts).add(
      vault,
      const SshKeyService().importOpenSsh(fixtureBytes('setup_key_fake')),
      label: 'my phone key',
    );
    final secret = await SecretRepository(
      app.db,
      hosts,
    ).add(vault, label: 'Phone A', passphrase: bytesOf('FAKE-pass'));

    await tester.tap(find.text('Add host'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('host-scan')));
    await tester.pumpAndSettle();
    app.camera.show(bytesOf('FAKE not a host'));
    await tester.pumpAndSettle();
    expect(find.text('This code does not hold a host.'), findsOneWidget);

    app.camera.show(fixtureBytes('host_code_fake.json'));
    await tester.pumpAndSettle();
    expect(find.text('Add "alpha"?'), findsOneWidget);
    expect(find.textContaining('SHA256:RroJHSFXc93u'), findsOneWidget);
    expect(find.text('your "my phone key"'), findsOneWidget);
    expect(find.text('your "Phone A"'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('host-code-add')));
    await tester.pumpAndSettle();
    expect(find.text('New host'), findsNothing);
    final host = (await hosts.all()).single;
    expect(host.name, 'alpha');
    expect(host.prebootKey!.fingerprint, startsWith('SHA256:RroJHSFXc93u'));
    expect(host.keyId, key.id);
    expect(host.secretId, secret.id);
    expect(host.profileId, UnlockProfile.debian.id);
  });
}
