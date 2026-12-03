import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers.dart';
import '../credentials/credentials_screen.dart';
import '../help/help_screen.dart';
import '../secrets/secret_form_screen.dart';
import 'host_form_screen.dart';

/// First-run checklist on the empty Hosts tab; the credential steps tick themselves.
class GettingStarted extends ConsumerWidget {
  const GettingStarted({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasKey = ref.watch(
      keysProvider.select((k) => k.value?.isNotEmpty ?? false),
    );
    final hasSecret = ref.watch(
      secretsProvider.select((s) => s.value?.isNotEmpty ?? false),
    );
    void open(Widget screen) => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => screen),
    );
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
          children: [
            Text('Getting started', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              'No hosts yet. Four steps lead to the first unlock.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  _Step(
                    number: 1,
                    title: 'Prepare the server',
                    subtitle: 'Dropbear in the initramfs, with cryptroot-unlock',
                    onTap: () => open(const HelpScreen()),
                  ),
                  _Step(
                    number: 2,
                    title: 'Add an SSH key',
                    subtitle: 'Generate or import one for this device',
                    done: hasKey,
                    onTap: () => addSshKey(context),
                  ),
                  _Step(
                    number: 3,
                    title: 'Add the disk passphrase',
                    subtitle: 'The LUKS passphrase the server asks for at boot',
                    done: hasSecret,
                    onTap: () => open(const SecretFormScreen()),
                  ),
                  _Step(
                    number: 4,
                    title: 'Add the host',
                    subtitle: 'Its pre-boot address, the key and the passphrase',
                    onTap: () => open(const HostFormScreen()),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({
    required this.number,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.done = false,
  });

  final int number;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: ValueKey('start-step-$number'),
      leading: done
          ? Icon(
              Icons.check_circle,
              size: 32,
              color: scheme.primary,
              semanticLabel: 'Done',
            )
          : CircleAvatar(
              radius: 16,
              backgroundColor: scheme.secondaryContainer,
              foregroundColor: scheme.onSecondaryContainer,
              child: Text('$number'),
            ),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: done ? null : const Icon(Icons.chevron_right),
      onTap: done ? null : onTap,
    );
  }
}
