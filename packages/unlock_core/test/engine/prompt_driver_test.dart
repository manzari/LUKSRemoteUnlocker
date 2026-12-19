import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';
import 'package:unlock_core/engine.dart';

import 'fakes.dart';

/// A fake `systemd-tty-ask-password-agent --watch`: asks per disk, asks again after a wrong answer.
Future<void> agent(FakeExec exec) async {
  final s = exec.server;
  final lines = StreamIterator(
    exec.typed.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()),
  );
  for (final disk in s.disks) {
    while (!s.unlocked.contains(disk)) {
      exec.out('\x1b[1mPlease enter passphrase for disk $disk:\x1b[0m ');
      if (!await lines.moveNext()) return;
      s.received.add(bytes(lines.current));
      await exec.clock.sleep(s.unlockDelay);
      if (lines.current == (s.diskPassphrases[disk] ?? s.passphrase)) {
        s.unlocked.add(disk);
      }
    }
  }
  s.bootNow();
  for (final c in s.connections) {
    c.closed = true;
  }
  exec.finish(null);
}

void main() {
  HostPlan plan(World w, {String pass = fakePass, Map<String, String>? perDisk}) {
    w.server.overrides[0] = agent;
    final p = w.plan(w.host(), pass: pass, perDisk: perDisk);
    return HostPlan(
      host: p.host,
      privateKeyPem: p.privateKeyPem,
      secrets: p.secrets,
      profile: UnlockProfile.dracutSshd,
    );
  }

  test('answers each prompt in a pty and confirms the boot', () async {
    final w = World();
    w.server
      ..disks = ['root', 'data']
      ..diskPassphrases = {'data': 'fake-data-pass'};
    final events = await runAll(w.engine(), [
      plan(w, perDisk: {'data': 'fake-data-pass'}),
    ]);
    expect(resultOf(events), FinalState.unlocked, reason: messages(events));
    expect(w.server.ptyRequests, [true]);
    expect(w.server.received.map(utf8.decode), [fakePass, 'fake-data-pass']);
    expect(messages(events), isNot(contains(fakePass)));
    expect(messages(events), contains('Please enter passphrase for disk root:'));
  });

  test('a second prompt for the same disk is a wrong passphrase', () async {
    final w = World();
    final events = await runAll(w.engine(), [plan(w, pass: 'wrong')]);
    expect(resultOf(events), FinalState.wrongPassphrase);
    expect(w.server.received, hasLength(1));
  });

  test('the built-in profiles are valid', () {
    for (final p in UnlockProfile.builtIns) {
      expect(p.validate(), isEmpty, reason: p.id);
    }
    expect(
      const UnlockProfile(
        id: 'x',
        name: 'x',
        command: 'c',
        driver: UnlockDriverKind.pty,
        promptRegex: '(',
      ).validate(),
      isNotEmpty,
    );
  });
}
