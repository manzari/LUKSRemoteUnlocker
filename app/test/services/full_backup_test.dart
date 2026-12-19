import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:luks_remote_unlocker/data/database.dart';
import 'package:luks_remote_unlocker/data/drift_vault_store.dart';
import 'package:luks_remote_unlocker/data/host_repository.dart';
import 'package:luks_remote_unlocker/data/key_repository.dart';
import 'package:luks_remote_unlocker/data/profile_repository.dart';
import 'package:luks_remote_unlocker/data/secret_repository.dart';
import 'package:luks_remote_unlocker/services/config_transfer.dart';
import 'package:luks_remote_unlocker/services/full_backup.dart';
import 'package:luks_remote_unlocker/services/key_import.dart';
import 'package:unlock_core/unlock_core.dart';

import '../support/harness.dart';

const fakeLuksPassphrase = 'FAKE-luks-passphrase-äöü';

final class Side {
  Side._(this.db, this.vault) : hosts = HostRepository(db);

  static Future<Side> open() async {
    final db = memoryDatabase();
    final vault = await Vault.create(DriftVaultStore(db), kdf: fakeKdf);
    await vault.setPassword(bytesOf(fakeMasterPassword), params: fastParams);
    return Side._(db, vault);
  }

  final AppDatabase db;
  final Vault vault;
  final HostRepository hosts;
  late final keys = KeyRepository(db, hosts);
  late final secrets = SecretRepository(db, hosts);
  late final backup = FullBackup(
    db,
    ConfigTransfer(db, hosts, keys, secrets, ProfileRepository(db, hosts)),
    keys,
    secrets,
    importKeyInline,
    fakeKdf,
    fastParams,
  );
}

void main() {
  test('a backup restores hosts, keys and passphrases into another vault; '
      'a wrong password opens nothing', () async {
    final from = await Side.open();
    final to = await Side.open();
    addTearDown(from.db.close);
    addTearDown(to.db.close);
    final sshKey = const SshKeyService().generateEd25519(comment: 'phone');
    final key = await from.keys.add(from.vault, sshKey, label: 'phone key');
    final secret = await from.secrets.add(
      from.vault,
      label: 'root disk',
      passphrase: bytesOf(fakeLuksPassphrase),
    );
    final pin = HostKey('ssh-ed25519', 'SHA256:${'A' * 43}');
    await from.hosts.save(
      Host(
        id: 'a',
        name: 'alpha',
        preboot: [const Endpoint('alpha.lan', 2222)],
        keyId: key.id,
        secretId: secret.id,
        prebootKey: pin,
      ),
    );

    final password = bytesOf('FAKE-backup-password');
    final file = await from.backup.create(from.vault, password);
    expect((file.hosts, file.keys, file.passphrases), (1, 1, 1));
    final text = utf8.decode(file.bytes);
    expect(text, isNot(contains('alpha')));
    expect(text, isNot(contains('PRIVATE KEY')));

    await expectLater(
      to.backup.preview(to.vault, file.bytes, bytesOf('FAKE-wrong-password')),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('Wrong password'),
        ),
      ),
    );
    await expectLater(
      to.backup.preview(to.vault, bytesOf('{"format":"x"}'), password),
      throwsFormatException,
    );

    final plan = await to.backup.preview(to.vault, file.bytes, password);
    expect(plan.newHosts, ['alpha']);
    expect((plan.newKeys, plan.newPassphrases), (1, 1));
    expect(await to.backup.apply(to.vault, plan), 1);

    final host = (await to.hosts.all()).single;
    expect(host.prebootKey, pin);
    final restoredKey = (await to.keys.all()).single;
    expect(host.keyId, restoredKey.id);
    expect(restoredKey.fingerprint, sshKey.fingerprint);
    expect(restoredKey.label, 'phone key');
    expect(
      utf8.decode(await to.secrets.reveal(to.vault, host.secretId!)),
      fakeLuksPassphrase,
    );

    final again = await to.backup.preview(to.vault, file.bytes, password);
    expect(again.isEmpty, isTrue);
    expect(again.existingHosts, ['alpha']);
  });
}
