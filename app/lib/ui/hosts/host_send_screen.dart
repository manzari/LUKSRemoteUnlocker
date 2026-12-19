import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../providers.dart';
import '../../services/host_transfer.dart';
import '../common/messages.dart';
import '../vault/unlock.dart';

const transferWarning =
    'The QR codes contain the private SSH key and the disk passphrases of '
    'this server unprotected. Anyone who sees or films the screen has them.\n\n'
    'Do the transfer only where nobody else and no camera can see the '
    'screen: not in a public place, not in a shared office, not with a '
    'window behind the phone, and not during a video call or screen '
    'sharing.';

/// Hands the saved host [hostId] to another device over QR codes, after a fresh unlock and a warning.
Future<void> sendHost(BuildContext context, WidgetRef ref, String hostId) async {
  final vault = await requireVault(
    context,
    ref,
    fresh: true,
    reason: 'Sending a server with its key and passphrases needs a fresh unlock.',
  );
  if (vault == null || !context.mounted) return;
  final ok = await confirm(
    context,
    title: 'Send to another device?',
    message: transferWarning,
    action: 'Show the codes',
  );
  if (!ok || !context.mounted) return;
  final List<Uint8List> codes;
  final String name;
  try {
    final host = await ref.read(hostRepositoryProvider).get(hostId);
    if (host == null) throw const FormatException('The host was deleted.');
    final payload = await ref.read(hostTransferProvider).export(vault, host);
    final bytes = payload.encode();
    payload.wipe();
    try {
      codes = transferCodes(bytes);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
    name = host.name;
  } on Object catch (e) {
    if (context.mounted) showMessage(context, describeError(e));
    return;
  }
  if (!context.mounted) {
    for (final c in codes) {
      c.fillRange(0, c.length, 0);
    }
    return;
  }
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => HostSendScreen(name: name, codes: codes),
    ),
  );
}

/// Shows the codes of one transfer; they are overwritten when the screen closes.
class HostSendScreen extends ConsumerStatefulWidget {
  const HostSendScreen({super.key, required this.name, required this.codes});

  final String name;
  final List<Uint8List> codes;

  @override
  ConsumerState<HostSendScreen> createState() => _HostSendScreenState();
}

class _HostSendScreenState extends ConsumerState<HostSendScreen> {
  int _index = 0;

  @override
  void dispose() {
    for (final c in widget.codes) {
      c.fillRange(0, c.length, 0);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The codes do not outlive the unlock that released them.
    ref.listen(vaultControllerProvider.select((s) => s.isUnlocked), (
      _,
      unlocked,
    ) {
      if (!unlocked && mounted) Navigator.pop(context);
    });
    final total = widget.codes.length;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('Send "${widget.name}"')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'On the other device: Hosts, Add host, Scan QR code. '
              '${total == 1 ? 'Scan this code.' : 'Scan all $total codes, in any order.'}',
            ),
            const SizedBox(height: 16),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: QrImageView.withQr(
                    key: ValueKey('transfer-code-$_index'),
                    qr: QrCode.fromUint8List(
                      data: widget.codes[_index],
                      errorCorrectLevel: QrErrorCorrectLevel.L,
                    ),
                    backgroundColor: Colors.white,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Code ${_index + 1} of $total',
              key: const ValueKey('transfer-position'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            if (total > 1) ...[
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: _index == 0
                        ? null
                        : () => setState(() => _index--),
                    icon: const Icon(Icons.chevron_left),
                    label: const Text('Previous'),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: _index == total - 1
                        ? null
                        : () => setState(() => _index++),
                    icon: const Icon(Icons.chevron_right),
                    label: const Text('Next'),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 24),
            Text(
              'The codes hold the private key and the passphrases '
              'unprotected. Close this screen as soon as the other device '
              'has them. Afterwards both devices hold the same key and '
              'passphrases, so they cannot be revoked separately.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
