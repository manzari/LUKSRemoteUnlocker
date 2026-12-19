import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:unlock_core/unlock_core.dart';

import '../../providers.dart';
import '../../run/run_controller.dart';
import '../../run/run_providers.dart';
import '../common/messages.dart';
import '../run/run_screen.dart';

const watchLimits = [
  Duration(minutes: 30),
  Duration(hours: 1),
  Duration(hours: 2),
  Duration(hours: 4),
];

const defaultWatchLimit = Duration(hours: 2);

String watchLimitLabel(Duration d) => d.inMinutes < 60
    ? '${d.inMinutes} minutes'
    : d.inHours == 1
    ? '1 hour'
    : '${d.inHours} hours';

/// Why a host cannot be watched; null when it can.
String? watchBlocker(Host h) {
  if (h.keyId == null) return 'no SSH key';
  if (h.secretId == null) return 'no passphrase';
  if (h.prebootKey == null) return 'host key not pinned, unlock it once first';
  return null;
}

/// Asks for hosts and a time limit, then starts an armed watch.
Future<void> startWatch(BuildContext context, WidgetRef ref) async {
  if (ref.read(runControllerProvider)?.running ?? false) {
    await openRunScreen(context);
    return;
  }
  final List<Host> hosts;
  try {
    hosts = await ref.read(hostRepositoryProvider).all();
  } on Object catch (e) {
    if (context.mounted) showMessage(context, describeError(e));
    return;
  }
  if (!context.mounted) return;
  if (!hosts.any((h) => watchBlocker(h) == null)) {
    showMessage(
      context,
      'No host is ready for a watch. A host needs an SSH key, a passphrase '
      'and a pinned host key.',
    );
    return;
  }
  final choice = await showDialog<WatchChoice>(
    context: context,
    builder: (_) => WatchDialog(hosts),
  );
  if (choice == null || !context.mounted) return;
  await startRun(
    context,
    ref,
    PickedHosts(choice.hostIds),
    watchLimit: choice.limit,
  );
}

typedef WatchChoice = ({Set<String> hostIds, Duration limit});

class WatchDialog extends StatefulWidget {
  const WatchDialog(this.hosts, {super.key});

  final List<Host> hosts;

  @override
  State<WatchDialog> createState() => _WatchDialogState();
}

class _WatchDialogState extends State<WatchDialog> {
  late final _picked = {
    for (final h in widget.hosts)
      if (h.enabled && watchBlocker(h) == null) h.id,
  };
  var _limit = defaultWatchLimit;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Armed watch'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Unlocks each chosen host every time it reboots, until the '
                'time limit is over. The keys and passphrases of these hosts '
                'stay in memory for that time. A wrong passphrase or a '
                'changed host key ends the watch.',
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<Duration>(
                key: const ValueKey('watch-limit'),
                initialValue: _limit,
                decoration: const InputDecoration(labelText: 'Time limit'),
                items: [
                  for (final d in watchLimits)
                    DropdownMenuItem(
                      value: d,
                      child: Text(watchLimitLabel(d)),
                    ),
                ],
                onChanged: (d) => setState(() => _limit = d ?? _limit),
              ),
              const SizedBox(height: 8),
              for (final h in widget.hosts)
                CheckboxListTile(
                  key: ValueKey('watch-host-${h.id}'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(h.name),
                  subtitle: switch (watchBlocker(h)) {
                    final String why => Text(why),
                    null => null,
                  },
                  value: _picked.contains(h.id),
                  onChanged: watchBlocker(h) != null
                      ? null
                      : (v) => setState(
                          () => v ?? false
                              ? _picked.add(h.id)
                              : _picked.remove(h.id),
                        ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('watch-arm'),
          onPressed: _picked.isEmpty
              ? null
              : () => Navigator.pop<WatchChoice>(context, (
                  hostIds: {..._picked},
                  limit: _limit,
                )),
          child: const Text('Arm'),
        ),
      ],
    );
  }
}
