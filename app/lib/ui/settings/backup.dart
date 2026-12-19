import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers.dart';
import '../../services/full_backup.dart';
import '../../services/host_transfer.dart';
import '../common/messages.dart';
import '../common/password_fields.dart';
import '../vault/unlock.dart';

String backupFileName(DateTime d) {
  String two(int n) => n.toString().padLeft(2, '0');
  return 'luks-remote-unlocker-backup-${d.year}-${two(d.month)}-${two(d.day)}.json';
}

void _wipe(Uint8List b) => b.fillRange(0, b.length, 0);

String _count(int n, String noun) => '$n $noun${n == 1 ? '' : 's'}';

/// Asks for the vault and a new password, then saves an encrypted backup of everything.
Future<void> createBackup(BuildContext context, WidgetRef ref) async {
  final vault = await requireVault(
    context,
    ref,
    fresh: true,
    reason: 'A backup contains every SSH key and passphrase.',
  );
  if (vault == null || !context.mounted) return;
  final password = await askNewPassword(
    context,
    title: 'Backup password',
    message:
        'The backup is encrypted with this password. Without it the backup '
        'cannot be read, and nobody can reset it.',
  );
  if (password == null) return;
  try {
    final file = await ref.read(fullBackupProvider).create(vault, password);
    final saved = await ref
        .read(platformServicesProvider)
        .saveConfigFile(backupFileName(DateTime.now()), file.bytes);
    if (!saved || !context.mounted) return;
    showMessage(
      context,
      'Backed up ${_count(file.hosts, 'host')}, '
      '${_count(file.keys, 'SSH key')} and '
      '${_count(file.passphrases, 'passphrase')}.',
    );
  } on Object catch (e) {
    if (context.mounted) showMessage(context, describeError(e));
  } finally {
    _wipe(password);
  }
}

/// Picks a backup file, asks for its password and adds what is not here yet.
Future<void> restoreBackup(BuildContext context, WidgetRef ref) async {
  final backup = ref.read(fullBackupProvider);
  RestorePlan? plan;
  try {
    final file = await ref.read(platformServicesProvider).pickConfigFile();
    if (file == null || !context.mounted) return;
    final password = await showDialog<Uint8List>(
      context: context,
      builder: (_) => const _PasswordDialog(),
    );
    if (password == null || !context.mounted) return;
    try {
      final vault = await requireVault(
        context,
        ref,
        reason: 'Restoring stores the keys and passphrases in the vault.',
      );
      if (vault == null) return;
      plan = await backup.preview(vault, file.bytes, password);
    } finally {
      _wipe(password);
    }
    if (!context.mounted) return;
    if (plan.isEmpty) {
      await inform(
        context,
        title: 'Nothing to restore',
        message: 'Everything in this backup is already here.',
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => RestoreDialog(plan!),
    );
    if (ok != true || !context.mounted) return;
    final vault = await requireVault(context, ref);
    if (vault == null) return;
    final added = await backup.apply(vault, plan);
    if (!context.mounted) return;
    showMessage(
      context,
      'Restored ${_count(added, 'host')}, '
      '${_count(plan.newKeys, 'SSH key')} and '
      '${_count(plan.newPassphrases, 'passphrase')}.',
    );
  } on Object catch (e) {
    if (context.mounted) {
      await inform(
        context,
        title: 'Cannot restore this backup',
        message: describeError(e),
      );
    }
  } finally {
    plan?.wipe();
  }
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog();

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _password = TextEditingController();

  @override
  void dispose() {
    _password
      ..clear()
      ..dispose();
    super.dispose();
  }

  void _submit() {
    if (_password.text.isEmpty) return;
    final bytes = textBytes(_password);
    _password.clear();
    Navigator.pop(context, bytes);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Backup password'),
    content: TextField(
      key: const ValueKey('backup-password'),
      controller: _password,
      autofocus: true,
      obscureText: true,
      enableSuggestions: false,
      autocorrect: false,
      decoration: const InputDecoration(labelText: 'Password'),
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('backup-open'),
        onPressed: _submit,
        child: const Text('Open'),
      ),
    ],
  );
}

class RestoreDialog extends StatelessWidget {
  const RestoreDialog(this.plan, {super.key});

  final RestorePlan plan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget section(String title, List<String> lines) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleSmall),
          for (final l in lines) Text(l),
        ],
      ),
    );
    String credential(ReceivedCredential c) => c.alreadyHere
        ? '"${c.sentLabel}" is already here as "${c.localLabel}"'
        : c.renamed
        ? 'Add "${c.sentLabel}" as "${c.localLabel}" (the name is taken)'
        : 'Add "${c.sentLabel}"';
    return AlertDialog(
      title: const Text('Restore this backup?'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Only what is missing is added. Nothing that is already here '
                'is changed, and the pinned host keys of the backup are kept.',
              ),
              if (plan.newHosts.isNotEmpty)
                section('Hosts to add', plan.newHosts),
              if (plan.existingHosts.isNotEmpty)
                section('Hosts already here, skipped', plan.existingHosts),
              if (plan.keys.isNotEmpty)
                section('SSH keys', plan.keys.map(credential).toList()),
              if (plan.passphrases.isNotEmpty)
                section(
                  'Passphrases',
                  plan.passphrases.map(credential).toList(),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('backup-restore'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Restore'),
        ),
      ],
    );
  }
}
