import 'package:test/test.dart';
import 'package:unlock_core/engine.dart';

import 'fakes.dart';

void main() {
  test('unlocks again after a reboot and ends at the limit', () async {
    final w = World();
    final events = <HostEvent>[];
    var rebooted = false;
    final watch = w.engine().watch([
      w.plan(w.host()),
    ], limit: const Duration(minutes: 30));
    await for (final e in watch) {
      events.add(e);
      if (!rebooted && e.message.contains('unlocked 1 so far')) {
        rebooted = true;
        w.server.reboot();
      }
    }
    expect(resultOf(events), FinalState.watchEnded, reason: messages(events));
    expect(events.last.message, contains('unlocked 2 times'));
    expect(w.server.received, hasLength(2));
    expect(w.clock.elapsed, greaterThanOrEqualTo(const Duration(minutes: 30)));
    expect(events.where((e) => e.isFinal), hasLength(1));
  });

  test('a wrong passphrase ends the watch for every host', () async {
    final w = World(servers: 2);
    w.servers[1].prebootDelay = const Duration(minutes: 1);
    final events = await w
        .engine()
        .watch([
          w.plan(w.host()),
          w.plan(w.host(index: 1), pass: 'wrong'),
        ], limit: const Duration(hours: 2))
        .toList();
    expect(resultOf(events, 'h1'), FinalState.wrongPassphrase);
    expect(resultOf(events), FinalState.cancelled, reason: messages(events));
    expect(
      events.lastWhere((e) => e.hostId == 'h0').message,
      contains('host1 reported Wrong passphrase'),
    );
    expect(w.clock.elapsed, lessThan(const Duration(minutes: 5)));
  });

  test('a host without a pinned pre-boot key is not watched', () async {
    final w = World();
    final events = await w
        .engine()
        .watch([
          w.plan(w.host(pinned: false)),
        ], limit: const Duration(minutes: 5))
        .toList();
    expect(resultOf(events), FinalState.error);
    expect(w.ssh.connectedTo, isEmpty);
  });
}
