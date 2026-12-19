import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers.dart';
import '../../services/config_file.dart';
import '../../services/config_transfer.dart';
import '../../services/host_transfer.dart';
import '../common/messages.dart';
import '../scan/qr_scan_screen.dart';
import '../vault/unlock.dart';

/// Scans a host code or the codes of a transfer and adds the host after one confirmation.
///
/// True when a host was added.
Future<bool> scanHost(BuildContext context, WidgetRef ref) async {
  final assembler = TransferAssembler();
  final Object? scanned;
  try {
    scanned = await scanQrCode<Object>(
      context,
      title: 'Scan a host',
      hint:
          'Point the camera at the host code of the server setup tool, or at '
          'the codes another device shows for a server.',
      onCode: (code) {
        if (isTransferCode(code)) return _transferStep(assembler, code);
        if (assembler.scanned > 0) {
          return const ScanRejected('This code is not part of the transfer.');
        }
        try {
          return ScanDone(decodeHostCode(code));
        } on FormatException catch (e) {
          return ScanRejected(e.message);
        }
      },
    );
  } finally {
    assembler.clear();
  }
  if (scanned == null || !context.mounted) {
    if (scanned is TransferPayload) scanned.wipe();
    return false;
  }
  return switch (scanned) {
    final ConfigHost host => addScannedHost(context, ref, host),
    final TransferPayload payload => _receive(context, ref, payload),
    _ => false,
  };
}

ScanStep<Object> _transferStep(TransferAssembler assembler, Uint8List code) {
  switch (assembler.add(code)) {
    case TransferCodeResult.unsupported:
      return const ScanRejected(
        'This transfer code cannot be read. Update both devices to the same '
        'version of the app.',
      );
    case TransferCodeResult.otherTransfer:
      return const ScanRejected(
        'This code belongs to another transfer. Close the scanner to start '
        'again.',
      );
    case TransferCodeResult.added || TransferCodeResult.known:
      return ScanMore(
        '${assembler.scanned} of ${assembler.total} codes scanned. '
        'Still missing: ${assembler.missing.join(', ')}.',
      );
    case TransferCodeResult.complete:
      Uint8List? bytes;
      try {
        bytes = assembler.payload();
        return ScanDone(TransferPayload.decode(bytes));
      } on FormatException catch (e) {
        assembler.clear();
        return ScanRejected(e.message);
      } finally {
        bytes?.fillRange(0, bytes.length, 0);
      }
  }
}

/// Stores a received server in the vault of this device after one confirmation.
Future<bool> _receive(
  BuildContext context,
  WidgetRef ref,
  TransferPayload payload,
) async {
  final vault = await requireVault(
    context,
    ref,
    reason:
        'The received key and passphrases are stored encrypted in the vault '
        'of this device.',
  );
  if (vault == null || !context.mounted) {
    payload.wipe();
    return false;
  }
  final transfer = ref.read(hostTransferProvider);
  ReceivePlan? plan;
  try {
    plan = await transfer.preview(vault, payload);
    if (!context.mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => ReceiveDialog(plan: plan!),
    );
    if (ok != true) return false;
    await transfer.apply(vault, plan);
    if (context.mounted) showMessage(context, 'Added "${plan.host.name}".');
    return true;
  } on Object catch (e) {
    if (context.mounted) {
      await inform(
        context,
        title: 'Nothing was imported',
        message: describeError(e),
      );
    }
    return false;
  } finally {
    plan?.wipe();
  }
}

class ReceiveDialog extends StatelessWidget {
  const ReceiveDialog({super.key, required this.plan});

  final ReceivePlan plan;

  static String _line(ReceivedCredential c) => c.alreadyHere
      ? '"${c.localLabel}" is already here and is used'
      : c.renamed
      ? 'Stored as "${c.localLabel}", because "${c.sentLabel}" is taken'
      : 'Stored as "${c.localLabel}"';

  @override
  Widget build(BuildContext context) {
    final host = plan.host;
    if (plan.nameTaken) {
      return AlertDialog(
        title: const Text('Host already exists'),
        content: Text(
          'A host named "${host.name}" exists here. Rename or delete it, '
          'then repeat the transfer. Nothing was imported.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Close'),
          ),
        ],
      );
    }
    final theme = Theme.of(context);
    Widget row(String label, List<String> values) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.labelMedium),
          for (final v in values) Text(v),
        ],
      ),
    );
    return AlertDialog(
      title: Text('Import "${host.name}"?'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Nothing is stored until you tap Import. The key and the '
                'passphrases go into the vault of this device.',
              ),
              row('Pre-boot', [host.preboot.join(', ')]),
              row('Pinned pre-boot host key', [
                host.prebootKey?.toString() ??
                    'None; you confirm it on the first connect.',
              ]),
              row('SSH key', [
                if (plan.key case final k?) _line(k) else 'None',
              ]),
              row('Passphrases', [
                if (plan.passphrases.isEmpty) 'None',
                for (final p in plan.passphrases) _line(p),
              ]),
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
          key: const ValueKey('receive-import'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Import'),
        ),
      ],
    );
  }
}

/// Shows what [host] would add, and adds it with its pinned key when confirmed.
Future<bool> addScannedHost(
  BuildContext context,
  WidgetRef ref,
  ConfigHost host,
) async {
  final transfer = ref.read(configTransferProvider);
  try {
    final plan = await transfer.previewHost(host);
    if (!context.mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => HostCodeDialog(plan: plan, name: host.host.name),
    );
    if (ok != true) return false;
    await transfer.apply(plan, trustPins: true);
    if (context.mounted) showMessage(context, 'Added "${host.host.name}".');
    return true;
  } on Object catch (e) {
    if (context.mounted) showMessage(context, describeError(e));
    return false;
  }
}

class HostCodeDialog extends StatelessWidget {
  const HostCodeDialog({super.key, required this.plan, required this.name});

  final ImportPlan plan;
  final String name;

  @override
  Widget build(BuildContext context) {
    final host = plan.hosts.firstOrNull;
    if (host == null) {
      return AlertDialog(
        title: const Text('Host already exists'),
        content: Text(
          'A host named "$name" exists here. Rename or delete it, then scan '
          'the code again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Close'),
          ),
        ],
      );
    }
    final theme = Theme.of(context);
    String credential(ReferenceKind kind, String? id, Relink? link) {
      if (link != null) return 'your "${link.localLabel}"';
      final missing = plan.unlinked.where((u) => u.kind == kind).firstOrNull;
      if (missing != null) {
        return '"${missing.label}" is not stored here yet. Add it under '
            'Credentials, then assign it in the host form.';
      }
      return id == null ? 'none named; assign one in the host form' : 'set';
    }

    Widget row(String label, String value, {bool mono = false}) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.labelMedium),
          Text(
            value,
            style: mono
                ? theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace')
                : null,
          ),
        ],
      ),
    );

    return AlertDialog(
      title: Text('Add "${host.name}"?'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              row('Pre-boot', host.preboot.join(', ')),
              row('Login user', host.user),
              row('Post-boot', host.postboot.toString()),
              if (host.prebootKey case final key?) ...[
                row('Pinned pre-boot host key', key.toString(), mono: true),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'The disk passphrase is sent only to a server that shows '
                    'this key. Add the host only if the code comes from your '
                    'own server.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ] else
                row(
                  'Pre-boot host key',
                  'Not in the code; you confirm it on the first connect.',
                ),
              row(
                'SSH key',
                credential(
                  ReferenceKind.sshKey,
                  host.keyId,
                  plan.keys.firstOrNull,
                ),
              ),
              row(
                'Passphrase',
                credential(
                  ReferenceKind.passphrase,
                  host.secretId,
                  plan.passphrases
                      .where((p) => p.usedBy.contains(host.name))
                      .firstOrNull,
                ),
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
          key: const ValueKey('host-code-add'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Add host'),
        ),
      ],
    );
  }
}
