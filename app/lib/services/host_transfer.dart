import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:unlock_core/unlock_core.dart';

import '../data/database.dart';
import '../data/errors.dart';
import '../data/key_repository.dart';
import '../data/secret_repository.dart';
import 'config_file.dart';
import 'config_transfer.dart';
import 'key_import.dart';

const String transferFormat = 'luks-remote-unlocker-transfer';
const int transferVersion = 1;

/// Small enough for a QR code that a phone reads easily from another screen.
const int transferChunkBytes = 600;
const int maxTransferCodes = 60;

const _magic = [0x4c, 0x52, 0x55, 0x54]; // "LRUT"
const _headerBytes = 11;

void _wipe(Uint8List? bytes) => bytes?.fillRange(0, bytes.length, 0);

/// One server with its secrets in clear, as it travels between two devices.
final class TransferPayload {
  TransferPayload({required this.config, this.keyPem, required this.passphrases});

  /// Exactly one host, plus its custom profile if it has one.
  final ConfigFile config;
  final Uint8List? keyPem;

  /// Passphrase bytes by the label the host names them with.
  final Map<String, Uint8List> passphrases;

  ConfigHost get host => config.hosts.single;

  void wipe() {
    _wipe(keyPem);
    passphrases.values.forEach(_wipe);
  }

  Uint8List encode() => utf8.encode(
    jsonEncode({
      'format': transferFormat,
      'version': transferVersion,
      'config': config.toJson(),
      'sshKey': keyPem == null ? null : utf8.decode(keyPem!),
      'passphrases': {
        for (final MapEntry(:key, :value) in passphrases.entries)
          key: base64.encode(value),
      },
    }),
  );

  /// Strict; throws a [FormatException] with a message fit for the UI.
  static TransferPayload decode(Uint8List bytes) {
    const invalid = FormatException('The transferred data cannot be read.');
    Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on Object {
      throw invalid;
    }
    if (json is! Map<String, Object?> || json['format'] != transferFormat) {
      throw invalid;
    }
    final version = json['version'];
    if (version is int && version > transferVersion) {
      throw const FormatException(
        'The other device runs a newer version of the app. Update this app '
        'to receive the server.',
      );
    }
    if (version != transferVersion) throw invalid;
    final config = ConfigFile.fromJson(json['config']);
    final key = json['sshKey'];
    final secrets = json['passphrases'];
    if (config.hosts.length != 1 ||
        (key != null && key is! String) ||
        secrets is! Map<String, Object?>) {
      throw invalid;
    }
    final passphrases = <String, Uint8List>{};
    try {
      for (final MapEntry(key: label, :value) in secrets.entries) {
        passphrases[label] = base64.decode(value! as String);
      }
    } on Object {
      passphrases.values.forEach(_wipe);
      throw invalid;
    }
    return TransferPayload(
      config: config,
      keyPem: key == null ? null : utf8.encode(key as String),
      passphrases: passphrases,
    );
  }
}

/// Splits [payload] into the contents of the QR codes of one transfer.
List<Uint8List> transferCodes(Uint8List payload, {Random? random}) {
  final packed = Uint8List.fromList(zlib.encode(payload));
  final total = max(1, (packed.length / transferChunkBytes).ceil());
  if (total > maxTransferCodes) {
    _wipe(packed);
    throw const FormatException('This server is too large for a transfer.');
  }
  final rng = random ?? Random.secure();
  final id = [for (var i = 0; i < 4; i++) rng.nextInt(256)];
  final codes = [
    for (var i = 0; i < total; i++)
      Uint8List.fromList([
        ..._magic,
        transferVersion,
        ...id,
        i,
        total,
        ...packed.sublist(
          i * transferChunkBytes,
          min(packed.length, (i + 1) * transferChunkBytes),
        ),
      ]),
  ];
  _wipe(packed);
  return codes;
}

/// True for the content of a transfer code, whatever its version.
bool isTransferCode(Uint8List code) {
  if (code.length < _headerBytes) return false;
  for (var i = 0; i < _magic.length; i++) {
    if (code[i] != _magic[i]) return false;
  }
  return true;
}

enum TransferCodeResult { added, known, otherTransfer, unsupported, complete }

/// Collects the codes of one transfer, scanned in any order.
final class TransferAssembler {
  int? _id;
  int _total = 0;
  final Map<int, Uint8List> _parts = {};

  int get total => _total;

  int get scanned => _parts.length;

  /// Numbers of the codes that are still missing, starting at 1.
  List<int> get missing => [
    for (var i = 0; i < _total; i++)
      if (!_parts.containsKey(i)) i + 1,
  ];

  TransferCodeResult add(Uint8List code) {
    if (!isTransferCode(code) || code[4] != transferVersion) {
      return TransferCodeResult.unsupported;
    }
    final id = ByteData.sublistView(code, 5, 9).getUint32(0);
    final index = code[9];
    final total = code[10];
    if (total == 0 || total > maxTransferCodes || index >= total) {
      return TransferCodeResult.unsupported;
    }
    if (_id != null && (_id != id || _total != total)) {
      return TransferCodeResult.otherTransfer;
    }
    _id = id;
    _total = total;
    if (_parts.containsKey(index)) {
      return missing.isEmpty
          ? TransferCodeResult.complete
          : TransferCodeResult.known;
    }
    _parts[index] = Uint8List.fromList(code.sublist(_headerBytes));
    return missing.isEmpty
        ? TransferCodeResult.complete
        : TransferCodeResult.added;
  }

  /// The payload once every code is there; throws a [FormatException] when a code was damaged.
  Uint8List payload() {
    if (_total == 0 || missing.isNotEmpty) {
      throw const FormatException('The transfer is not complete.');
    }
    final packed = BytesBuilder(copy: false);
    for (var i = 0; i < _total; i++) {
      packed.add(_parts[i]!);
    }
    final bytes = packed.takeBytes();
    try {
      return Uint8List.fromList(zlib.decode(bytes));
    } on Object {
      throw const FormatException(
        'The codes do not fit together. Start the transfer again.',
      );
    } finally {
      _wipe(bytes);
    }
  }

  void clear() {
    _parts.values.forEach(_wipe);
    _parts.clear();
    _id = null;
    _total = 0;
  }
}

/// A key or passphrase of a received server: stored as [localLabel], or already here under it.
final class ReceivedCredential {
  const ReceivedCredential({
    required this.sentLabel,
    required this.localLabel,
    required this.alreadyHere,
  });

  final String sentLabel;
  final String localLabel;
  final bool alreadyHere;

  bool get renamed => !alreadyHere && !sameLabel(sentLabel, localLabel);
}

/// What receiving a server would store; nothing is written until [HostTransfer.apply].
final class ReceivePlan {
  ReceivePlan._({
    required this.payload,
    required this.host,
    required this.nameTaken,
    required this.key,
    required this.sshKey,
    required this.passphrases,
  });

  final TransferPayload payload;
  final Host host;

  /// A host with this name exists here, so nothing can be imported.
  final bool nameTaken;
  final ReceivedCredential? key;
  final SshKey? sshKey;
  final List<ReceivedCredential> passphrases;

  void wipe() {
    payload.wipe();
    _wipe(sshKey?.privateKeyPem);
  }
}

/// Hands one host with its key and passphrases to another device, and takes one in.
final class HostTransfer {
  HostTransfer(this._db, this._config, this._keys, this._secrets, this._importer);

  final AppDatabase _db;
  final ConfigTransfer _config;
  final KeyRepository _keys;
  final SecretRepository _secrets;
  final KeyImporter _importer;

  /// The payload for [host], with its secrets in clear; the caller wipes it.
  Future<TransferPayload> export(Vault vault, Host host) async {
    final config = await _config.describe(host);
    final described = config.hosts.single;
    final passphrases = <String, Uint8List>{};
    Uint8List? keyPem;
    try {
      if (host.keyId case final id? when described.key != null) {
        keyPem = await _keys.privateKeyPem(vault, id);
      }
      final labels = {for (final s in await _secrets.all()) s.id: s.label};
      for (final id in {?host.secretId, ...host.diskOverrides.values}) {
        final label = labels[id];
        if (label != null) {
          passphrases[label] = await _secrets.reveal(vault, id);
        }
      }
    } on Object {
      _wipe(keyPem);
      passphrases.values.forEach(_wipe);
      rethrow;
    }
    return TransferPayload(
      config: config,
      keyPem: keyPem,
      passphrases: passphrases,
    );
  }

  /// Plans [payload] against what is stored here. The plan owns the payload from now on.
  Future<ReceivePlan> preview(Vault vault, TransferPayload payload) async {
    try {
      final host = payload.host;
      final preview = await _config.plan(payload.config);
      SshKey? sshKey;
      ReceivedCredential? key;
      if (payload.keyPem case final pem?) {
        final imported = sshKey = await _importer(
          Uint8List.fromList(pem),
          null,
        );
        final stored = await _keys.all();
        final same = stored
            .where((k) => k.fingerprint == imported.fingerprint)
            .firstOrNull;
        final label = host.key?.label ?? host.host.name;
        key = ReceivedCredential(
          sentLabel: label,
          localLabel:
              same?.label ??
              freeImportName(label, [for (final k in stored) k.label]),
          alreadyHere: same != null,
        );
      }
      final stored = await _secrets.all();
      final taken = [for (final s in stored) s.label];
      final passphrases = <ReceivedCredential>[];
      for (final MapEntry(key: label, value: bytes)
          in payload.passphrases.entries) {
        final existing = stored.where((s) => sameLabel(s.label, label)).firstOrNull;
        var same = false;
        if (existing != null) {
          final local = await _secrets.reveal(vault, existing.id);
          same = _equal(local, bytes);
          _wipe(local);
        }
        final localLabel = same ? existing!.label : freeImportName(label, taken);
        if (!same) taken.add(localLabel);
        passphrases.add(
          ReceivedCredential(
            sentLabel: label,
            localLabel: localLabel,
            alreadyHere: same,
          ),
        );
      }
      return ReceivePlan._(
        payload: payload,
        host: host.host,
        nameTaken: preview.clashes.isNotEmpty,
        key: key,
        sshKey: sshKey,
        passphrases: passphrases,
      );
    } on Object {
      payload.wipe();
      rethrow;
    }
  }

  /// Stores the key and the passphrases in [vault] and adds the host, all or nothing.
  Future<void> apply(Vault vault, ReceivePlan plan) => _db.transaction(() async {
    if (plan.nameTaken) throw const ImportChangedException();
    final sent = plan.payload.host;
    KeyReference? keyRef;
    if (plan.sshKey case final sshKey?) {
      final key = plan.key!;
      if (!key.alreadyHere) {
        await _keys.add(vault, sshKey, label: key.localLabel);
      }
      keyRef = KeyReference(
        label: key.localLabel,
        type: sshKey.type.wireName,
        publicLine: sshKey.publicLine,
        fingerprint: sshKey.fingerprint,
      );
    }
    final local = <String, String>{};
    for (final p in plan.passphrases) {
      local[p.sentLabel] = p.localLabel;
      if (!p.alreadyHere) {
        await _secrets.add(
          vault,
          label: p.localLabel,
          passphrase: plan.payload.passphrases[p.sentLabel]!,
        );
      }
    }
    final file = ConfigFile(
      exportedAt: plan.payload.config.exportedAt,
      profiles: plan.payload.config.profiles,
      hosts: [
        ConfigHost(
          host: sent.host,
          key: keyRef,
          passphrase: local[sent.passphrase],
          diskPassphrases: {
            for (final MapEntry(key: disk, value: label)
                in sent.diskPassphrases.entries)
              disk: ?local[label],
          },
          profileRef: sent.profileRef,
        ),
      ],
    );
    final hostPlan = await _config.plan(file);
    if (hostPlan.hosts.length != 1) throw const ImportChangedException();
    await _config.apply(hostPlan, trustPins: true);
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
