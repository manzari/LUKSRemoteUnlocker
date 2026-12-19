import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers.dart';
import '../../services/config_file.dart';
import '../../services/config_transfer.dart';
import '../common/messages.dart';
import '../scan/qr_scan_screen.dart';

/// Scans a host code and adds its host after one confirmation; true when a host was added.
Future<bool> scanHost(BuildContext context, WidgetRef ref) async {
  final host = await scanQrCode<ConfigHost>(
    context,
    title: 'Scan a host',
    hint: 'Point the camera at the host code of the server setup tool.',
    onCode: (code) {
      try {
        return ScanDone(decodeHostCode(code));
      } on FormatException catch (e) {
        return ScanRejected(e.message);
      }
    },
  );
  if (host == null || !context.mounted) return false;
  return addScannedHost(context, ref, host);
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
