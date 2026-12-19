import 'package:meta/meta.dart';

enum UnlockDriverKind {
  stdin('stdin'),
  pty('pty');

  const UnlockDriverKind(this.id);

  final String id;

  static UnlockDriverKind fromId(String id) => values.firstWhere(
    (v) => v.id == id,
    orElse: () => throw FormatException('Unknown driver', id),
  );
}

/// How to run the unlock on the pre-boot server.
@immutable
final class UnlockProfile {
  const UnlockProfile({
    required this.id,
    required this.name,
    required this.command,
    this.driver = UnlockDriverKind.stdin,
    this.builtIn = false,
    this.promptRegex,
    this.successRegex,
    this.failureRegex,
  });

  /// Debian/Ubuntu `dropbear-initramfs` with `cryptroot-unlock`.
  static const debian = UnlockProfile(
    id: 'debian-cryptroot-unlock',
    name: 'Debian/Ubuntu cryptroot-unlock',
    command: 'cryptroot-unlock',
    builtIn: true,
  );

  /// Fedora/RHEL with `dracut-sshd`; also Arch with the systemd hooks.
  static const dracutSshd = UnlockProfile(
    id: 'fedora-dracut-sshd',
    name: 'Fedora/RHEL dracut-sshd',
    command: 'systemd-tty-ask-password-agent --watch',
    driver: UnlockDriverKind.pty,
    builtIn: true,
    promptRegex: r'Please enter passphrase for disk ([^:]+):',
  );

  /// Arch with the `encryptssh` hook of mkinitcpio-utils, whose login shell asks by itself.
  static const archEncryptSsh = UnlockProfile(
    id: 'arch-mkinitcpio-encryptssh',
    name: 'Arch mkinitcpio encryptssh',
    command: 'cryptsetup_shell',
    driver: UnlockDriverKind.pty,
    builtIn: true,
    promptRegex: r'Enter passphrase for ([^:]+):',
    failureRegex: r'No key available with this passphrase',
  );

  /// ZFS native encryption with `zfsunlock` of zfs-initramfs.
  static const zfsUnlock = UnlockProfile(
    id: 'zfs-zfsunlock',
    name: 'ZFS zfsunlock',
    command: 'zfsunlock',
    driver: UnlockDriverKind.pty,
    builtIn: true,
    promptRegex: r"Enter passphrase for '([^']+)':",
    successRegex: r'Password for .+ accepted',
    failureRegex: r'Incorrect key|Wrong password',
  );

  static const builtIns = [debian, dracutSshd, archEncryptSsh, zfsUnlock];

  final String id;
  final String name;
  final bool builtIn;
  final UnlockDriverKind driver;
  final String command;

  /// pty driver: finds a passphrase prompt; group 1, if any, is the disk name.
  final String? promptRegex;

  /// pty driver, optional: output that means the unlock is done.
  final String? successRegex;

  /// pty driver, optional: output that means the passphrase was rejected.
  final String? failureRegex;

  /// Problems with the patterns, empty when the profile is usable.
  List<String> validate() {
    String? bad(String what, String? pattern) {
      if (pattern == null) return null;
      try {
        RegExp(pattern);
        return null;
      } on FormatException catch (e) {
        return '$what pattern is invalid: ${e.message}';
      }
    }

    return [
      if (command.trim().isEmpty) 'command is empty',
      if (driver == UnlockDriverKind.pty && (promptRegex ?? '').isEmpty)
        'the pty driver needs a prompt pattern',
      ?bad('prompt', promptRegex),
      ?bad('success', successRegex),
      ?bad('failure', failureRegex),
    ];
  }

  UnlockProfile copyWith({
    String? id,
    String? name,
    String? command,
    bool? builtIn,
  }) => UnlockProfile(
    id: id ?? this.id,
    name: name ?? this.name,
    command: command ?? this.command,
    driver: driver,
    builtIn: builtIn ?? this.builtIn,
    promptRegex: promptRegex,
    successRegex: successRegex,
    failureRegex: failureRegex,
  );

  factory UnlockProfile.fromJson(Map<String, Object?> json) => UnlockProfile(
    id: json['id']! as String,
    name: json['name']! as String,
    command: json['command']! as String,
    driver: UnlockDriverKind.fromId(json['driver'] as String? ?? 'stdin'),
    builtIn: json['builtIn'] as bool? ?? false,
    promptRegex: json['promptRegex'] as String?,
    successRegex: json['successRegex'] as String?,
    failureRegex: json['failureRegex'] as String?,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'builtIn': builtIn,
    'driver': driver.id,
    'command': command,
    'promptRegex': promptRegex,
    'successRegex': successRegex,
    'failureRegex': failureRegex,
  };

  @override
  bool operator ==(Object other) =>
      other is UnlockProfile &&
      other.id == id &&
      other.name == name &&
      other.builtIn == builtIn &&
      other.driver == driver &&
      other.command == command &&
      other.promptRegex == promptRegex &&
      other.successRegex == successRegex &&
      other.failureRegex == failureRegex;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    builtIn,
    driver,
    command,
    promptRegex,
    successRegex,
    failureRegex,
  );
}
