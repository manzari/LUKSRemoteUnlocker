import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:unlock_core/unlock_core.dart';

import '../data/database.dart';
import '../data/errors.dart';
import '../data/key_repository.dart';
import '../data/secret_repository.dart';
import 'config_file.dart';
import 'config_transfer.dart';
import 'host_transfer.dart';
import 'key_import.dart';

const String backupFormat = 'luks-remote-unlocker-backup';
const int backupVersion = 1;

void _wipe(Uint8List? bytes) => bytes?.fillRange(0, bytes.length, 0);

const _unreadable = FormatException('This file is not a backup of this app.');

/// Encrypts [plain] under [password]: Argon2id, then XChaCha20-Poly1305 over the compressed bytes.
Future<Uint8List> sealBackup(
  Uint8List plain,
  Uint8List password, {
  required PasswordKdf kdf,
  required Argon2Params params,
}) async {
  final salt = randomBytes(saltLength);
  final key = await kdf(password, salt, params);
  final packed = Uint8List.fromList(zlib.encode(plain));
  try {
    final box = await sealBox(key, packed, _aad(params));
    return utf8.encode(
      jsonEncode({
        'format': backupFormat,
        'version': backupVersion,
        'kdf': 'argon2id',
        'memoryKiB': params.memoryKiB,
        'iterations': params.iterations,
        'parallelism': params.parallelism,
        'salt': base64.encode(salt),
        'nonce': base64.encode(box.nonce),
        'data': base64.encode(box.ciphertext),
      }),
    );
  } finally {
    _wipe(key);
    _wipe(packed);
  }
}

/// The plain bytes of a backup file; throws a [FormatException] with a message fit for the UI.
Future<Uint8List> openBackup(
  Uint8List file,
  Uint8List password, {
  required PasswordKdf kdf,
}) async {
  final Argon2Params params;
  final Uint8List salt, nonce, data;
  try {
    final json = jsonDecode(utf8.decode(file));
    if (json is! Map<String, Object?> || json['format'] != backupFormat) {
      throw _unreadable;
    }
    final version = json['version'];
    if (version is int && version > backupVersion) {
      throw const FormatException(
        'This backup was made by a newer version of the app. Update this app '
        'to restore it.',
      );
    }
    if (version != backupVersion || json['kdf'] != 'argon2id') {
      throw _unreadable;
    }
    params = Argon2Params(
      memoryKiB: json['memoryKiB']! as int,
      iterations: json['iterations']! as int,
      parallelism: json['parallelism']! as int,
    );
    salt = base64.decode(json['salt']! as String);
    nonce = base64.decode(json['nonce']! as String);
    data = base64.decode(json['data']! as String);
  } on FormatException catch (e) {
    throw identical(e, _unreadable) || e.message.startsWith('This backup')
        ? e
        : _unreadable;
  } on Object {
    throw _unreadable;
  }
  if (!params.isWithinBounds || salt.length != saltLength) throw _unreadable;
  final key = await kdf(password, salt, params);
  Uint8List? packed;
  try {
    packed = await openBox(key, nonce, data, _aad(params));
    if (packed == null) {
      throw const FormatException(
        'Wrong password, or the backup file is damaged.',
      );
    }
    return Uint8List.fromList(zlib.decode(packed));
  } finally {
    _wipe(key);
    _wipe(packed);
  }
}

Uint8List _aad(Argon2Params p) => utf8.encode(
  '$backupFormat/$backupVersion/${p.memoryKiB}/${p.iterations}/${p.parallelism}',
);

/// Everything the app stores, with the secrets in clear.
final class BackupContents {
  BackupContents({
    required this.config,
    required this.keys,
    required this.passphrases,
  });

  final ConfigFile config;

  /// Private keys as OpenSSH PEM, by label.
  final Map<String, Uint8List> keys;

  /// Passphrase bytes by label.
  final Map<String, Uint8List> passphrases;

  void wipe() {
    keys.values.forEach(_wipe);
    passphrases.values.forEach(_wipe);
  }

  Uint8List encode() => utf8.encode(
    jsonEncode({
      'config': config.toJson(),
      'sshKeys': {
        for (final e in keys.entries) e.key: base64.encode(e.value),
      },
      'passphrases': {
        for (final e in passphrases.entries) e.key: base64.encode(e.value),
      },
    }),
  );

  static BackupContents decode(Uint8List bytes) {
    final keys = <String, Uint8List>{};
    final passphrases = <String, Uint8List>{};
    try {
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      void read(Object? from, Map<String, Uint8List> into) {
        for (final e in (from! as Map<String, Object?>).entries) {
          into[e.key] = base64.decode(e.value! as String);
        }
      }

      read(json['sshKeys'], keys);
      read(json['passphrases'], passphrases);
      return BackupContents(
        config: ConfigFile.fromJson(json['config']),
        keys: keys,
        passphrases: passphrases,
      );
    } on Object catch (e) {
      keys.values.forEach(_wipe);
      passphrases.values.forEach(_wipe);
      throw e is FormatException ? e : _unreadable;
    }
  }
}

final class BackupFile {
  const BackupFile({
    required this.bytes,
    required this.hosts,
    required this.keys,
    required this.passphrases,
  });

  final Uint8List bytes;
  final int hosts;
  final int keys;
  final int passphrases;
}

/// What a restore would add; nothing is written until [FullBackup.apply].
final class RestorePlan {
  RestorePlan._({
    required this.contents,
    required this.newHosts,
    required this.existingHosts,
    required this.keys,
    required this.passphrases,
    required this._parsed,
  });

  final BackupContents contents;
  final List<String> newHosts;

  /// Hosts whose name exists here; they are skipped.
  final List<String> existingHosts;
  final List<ReceivedCredential> keys;
  final List<ReceivedCredential> passphrases;
  final Map<String, SshKey> _parsed;

  int get newKeys => keys.where((k) => !k.alreadyHere).length;

  int get newPassphrases => passphrases.where((p) => !p.alreadyHere).length;

  bool get isEmpty => newHosts.isEmpty && newKeys == 0 && newPassphrases == 0;

  void wipe() {
    contents.wipe();
    for (final k in _parsed.values) {
      _wipe(k.privateKeyPem);
    }
  }
}

/// A password-protected export of hosts, profiles, keys and passphrases, and its restore.
final class FullBackup {
  FullBackup(
    this._db,
    this._config,
    this._keys,
    this._secrets,
    this._importer,
    this._kdf,
    this._params,
  );

  final AppDatabase _db;
  final ConfigTransfer _config;
  final KeyRepository _keys;
  final SecretRepository _secrets;
  final KeyImporter _importer;
  final PasswordKdf _kdf;
  final Argon2Params _params;

  Future<BackupFile> create(Vault vault, Uint8List password) async {
    final contents = BackupContents(
      config: await _config.describeAll(),
      keys: {},
      passphrases: {},
    );
    Uint8List? plain;
    try {
      for (final k in await _keys.all()) {
        contents.keys[k.label] = await _keys.privateKeyPem(vault, k.id);
      }
      for (final s in await _secrets.all()) {
        contents.passphrases[s.label] = await _secrets.reveal(vault, s.id);
      }
      plain = contents.encode();
      return BackupFile(
        bytes: await sealBackup(plain, password, kdf: _kdf, params: _params),
        hosts: contents.config.hosts.length,
        keys: contents.keys.length,
        passphrases: contents.passphrases.length,
      );
    } finally {
      _wipe(plain);
      contents.wipe();
    }
  }

  /// Decrypts [file] and plans it against what is stored here. The caller wipes the plan.
  Future<RestorePlan> preview(
    Vault vault,
    Uint8List file,
    Uint8List password,
  ) async {
    final plain = await openBackup(file, password, kdf: _kdf);
    final BackupContents contents;
    try {
      contents = BackupContents.decode(plain);
    } finally {
      _wipe(plain);
    }
    final parsed = <String, SshKey>{};
    try {
      final storedKeys = await _keys.all();
      final keyLabels = [for (final k in storedKeys) k.label];
      final keys = <ReceivedCredential>[];
      for (final MapEntry(key: label, value: pem) in contents.keys.entries) {
        final key = parsed[label] = await _importer(
          Uint8List.fromList(pem),
          null,
        );
        final same = storedKeys
            .where((k) => k.fingerprint == key.fingerprint)
            .firstOrNull;
        final local = same?.label ?? freeImportName(label, keyLabels);
        if (same == null) keyLabels.add(local);
        keys.add(
          ReceivedCredential(
            sentLabel: label,
            localLabel: local,
            alreadyHere: same != null,
          ),
        );
      }
      final storedSecrets = await _secrets.all();
      final secretLabels = [for (final s in storedSecrets) s.label];
      final passphrases = <ReceivedCredential>[];
      for (final MapEntry(key: label, value: bytes)
          in contents.passphrases.entries) {
        final existing = storedSecrets
            .where((s) => sameLabel(s.label, label))
            .firstOrNull;
        var same = false;
        if (existing != null) {
          final local = await _secrets.reveal(vault, existing.id);
          same = _equal(local, bytes);
          _wipe(local);
        }
        final local = same
            ? existing!.label
            : freeImportName(label, secretLabels);
        if (!same) secretLabels.add(local);
        passphrases.add(
          ReceivedCredential(
            sentLabel: label,
            localLabel: local,
            alreadyHere: same,
          ),
        );
      }
      final hosts = await _config.plan(contents.config);
      return RestorePlan._(
        contents: contents,
        newHosts: [for (final h in hosts.hosts) h.name],
        existingHosts: hosts.clashes,
        keys: keys,
        passphrases: passphrases,
        parsed: parsed,
      );
    } on Object {
      contents.wipe();
      for (final k in parsed.values) {
        _wipe(k.privateKeyPem);
      }
      rethrow;
    }
  }

  /// Stores the new keys and passphrases in [vault] and adds the new hosts, all or nothing.
  Future<int> apply(Vault vault, RestorePlan plan) => _db.transaction(() async {
    final keyRefs = <String, KeyReference>{};
    for (final k in plan.keys) {
      final key = plan._parsed[k.sentLabel]!;
      if (!k.alreadyHere) await _keys.add(vault, key, label: k.localLabel);
      keyRefs[k.sentLabel] = KeyReference(
        label: k.localLabel,
        type: key.type.wireName,
        publicLine: key.publicLine,
        fingerprint: key.fingerprint,
      );
    }
    final labels = <String, String>{};
    for (final p in plan.passphrases) {
      labels[p.sentLabel] = p.localLabel;
      if (!p.alreadyHere) {
        await _secrets.add(
          vault,
          label: p.localLabel,
          passphrase: plan.contents.passphrases[p.sentLabel]!,
        );
      }
    }
    final sent = plan.contents.config;
    final file = ConfigFile(
      exportedAt: sent.exportedAt,
      profiles: sent.profiles,
      hosts: [
        for (final h in sent.hosts)
          ConfigHost(
            host: h.host,
            key: keyRefs[h.key?.label] ?? h.key,
            passphrase: labels[h.passphrase] ?? h.passphrase,
            diskPassphrases: {
              for (final MapEntry(key: disk, value: label)
                  in h.diskPassphrases.entries)
                disk: labels[label] ?? label,
            },
            profileRef: h.profileRef,
          ),
      ],
    );
    final hosts = await _config.plan(file);
    if (hosts.hosts.length != plan.newHosts.length) {
      throw const ImportChangedException();
    }
    return _config.apply(hosts, trustPins: true);
  });

  static bool _equal(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
