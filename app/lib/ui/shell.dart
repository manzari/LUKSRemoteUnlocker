import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../providers.dart';
import '../run/run_providers.dart';
import 'common/messages.dart';
import 'credentials/credentials_screen.dart';
import 'history/history_screen.dart';
import 'hosts/hosts_screen.dart';
import 'settings/settings_screen.dart';

/// Wider than this, the navigation moves into a side rail.
const double wideLayoutBreakpoint = 640;

class _Destination {
  const _Destination(this.label, this.icon, this.selectedIcon, this.page);

  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final Widget page;
}

const _destinations = [
  _Destination('Hosts', Icons.dns_outlined, Icons.dns, HostsScreen()),
  _Destination('History', Icons.history, Icons.history, HistoryScreen()),
  _Destination(
    'Credentials',
    Icons.key_outlined,
    Icons.key,
    CredentialsScreen(),
  ),
  _Destination(
    'Settings',
    Icons.settings_outlined,
    Icons.settings,
    SettingsScreen(),
  ),
];

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _index = 0;

  void _select(int index) => setState(() => _index = index);

  /// System back that the shell holds: off the first tab, or during a run.
  Future<void> _back() async {
    if (_index != 0) return _select(0);
    final leave = await confirm(
      context,
      title: 'Leave while unlocking?',
      message:
          'The run goes on in the background, and its result is kept in the '
          'history.',
      action: 'Leave',
      cancel: 'Stay',
    );
    if (leave) await ref.read(platformServicesProvider).moveToBackground();
  }

  @override
  Widget build(BuildContext context) {
    final running = ref.watch(
      runControllerProvider.select((r) => r?.running ?? false),
    );
    return PopScope<Object?>(
      canPop: _index == 0 && !running,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: _layout(),
    );
  }

  Widget _layout() {
    final page = _destinations[_index].page;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= wideLayoutBreakpoint) {
          return Scaffold(
            body: SafeArea(
              child: Row(
                children: [
                  NavigationRail(
                    selectedIndex: _index,
                    onDestinationSelected: _select,
                    labelType: NavigationRailLabelType.all,
                    destinations: [
                      for (final d in _destinations)
                        NavigationRailDestination(
                          icon: Icon(d.icon),
                          selectedIcon: Icon(d.selectedIcon),
                          label: Text(d.label),
                        ),
                    ],
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: page),
                ],
              ),
            ),
          );
        }
        return Scaffold(
          body: page,
          bottomNavigationBar: NavigationBar(
            selectedIndex: _index,
            onDestinationSelected: _select,
            destinations: [
              for (final d in _destinations)
                NavigationDestination(
                  icon: Icon(d.icon),
                  selectedIcon: Icon(d.selectedIcon),
                  label: d.label,
                ),
            ],
          ),
        );
      },
    );
  }
}
