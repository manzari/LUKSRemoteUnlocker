import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../log/sanitizer.dart';
import '../model/endpoint.dart';
import '../model/host.dart';
import '../model/host_event.dart';
import '../model/host_key.dart';
import '../model/unlock_profile.dart';
import '../net/system_boot_probe.dart';
import 'clock.dart';
import 'ports.dart';
import 'prompt_driver.dart';
import 'stdin_driver.dart';
import 'unlock_driver.dart';

final class EngineTimings {
  const EngineTimings({
    this.upCheckTimeout = const Duration(seconds: 3),
    this.tcpTimeout = const Duration(seconds: 3),
    this.pollInitial = const Duration(seconds: 2),
    this.pollMax = const Duration(seconds: 5),
    this.sshTimeout = const Duration(seconds: 15),
    this.bootPollInterval = const Duration(seconds: 2),
    this.bootCheckTimeout = const Duration(seconds: 3),
    this.lostAfterPassphraseBootTimeout = const Duration(seconds: 60),
    this.watchPollInterval = const Duration(seconds: 10),
    this.watchRetryDelay = const Duration(seconds: 30),
    this.driver = const DriverTimings(),
  });

  final Duration upCheckTimeout;
  final Duration tcpTimeout;
  final Duration pollInitial;
  final Duration pollMax;

  /// Key exchange plus login, not counting a host-key confirmation.
  final Duration sshTimeout;
  final Duration bootPollInterval;
  final Duration bootCheckTimeout;
  final Duration lostAfterPassphraseBootTimeout;

  /// How often an armed watch looks for the pre-boot key.
  final Duration watchPollInterval;

  /// Pause of an armed watch after a failed unlock.
  final Duration watchRetryDelay;
  final DriverTimings driver;
}

/// Everything one host's run needs; the caller owns and wipes the secrets.
final class HostPlan {
  const HostPlan({
    required this.host,
    required this.privateKeyPem,
    required this.secrets,
    this.profile = UnlockProfile.debian,
  });

  final Host host;

  /// Unencrypted OpenSSH private key.
  final Uint8List privateKeyPem;
  final SecretResolver secrets;
  final UnlockProfile profile;
}

/// Runs the unlock flow for several hosts in parallel. Does no persistence.
final class UnlockEngine {
  UnlockEngine({
    required this.reachability,
    required this.ssh,
    this.hostKeyPrompt,
    this.bootProbe = const SystemBootProbe(),
    this.clock = const SystemClock(),
    this.timings = const EngineTimings(),
    Map<UnlockDriverKind, UnlockDriver>? drivers,
  }) : drivers =
           drivers ??
           const {
             UnlockDriverKind.stdin: StdinDriver(),
             UnlockDriverKind.pty: PromptDriver(),
           };

  final Reachability reachability;
  final SshConnector ssh;

  /// Without a prompt, an unpinned pre-boot key ends in [FinalState.hostKeyMismatch].
  final HostKeyPrompt? hostKeyPrompt;

  /// Serves the http, https and icmp post-boot checks.
  final BootProbe bootProbe;
  final Clock clock;
  final EngineTimings timings;
  final Map<UnlockDriverKind, UnlockDriver> drivers;

  /// Controls of the runs that have not finished, by host id.
  final _runs = <Map<String, RunControl>>{};

  /// True while a stream returned by [run] has not finished.
  @visibleForTesting
  bool get hasActiveRuns => _runs.isNotEmpty;

  /// Starts when listened to; closes after every host reached a final state.
  ///
  /// [cancel] takes effect even before listening; cancelling the subscription cancels every host.
  Stream<HostEvent> run(List<HostPlan> plans) => _start(plans, null);

  /// Armed watch: unlocks each host every time it shows its pinned pre-boot key, until [limit] is over.
  ///
  /// Wrong passphrase or Host key mismatch on one host ends the watch for all.
  Stream<HostEvent> watch(List<HostPlan> plans, {required Duration limit}) {
    if (limit <= Duration.zero) throw ArgumentError('The limit must be positive');
    return _start(plans, limit);
  }

  Stream<HostEvent> _start(List<HostPlan> plans, Duration? watchLimit) {
    final ids = plans.map((p) => p.host.id).toSet();
    if (ids.length != plans.length) {
      throw ArgumentError('Host ids must be unique');
    }
    final controls = {for (final id in ids) id: RunControl(clock)};
    _runs.add(controls);
    Future<void>? finished;
    late final StreamController<HostEvent> events;
    events = StreamController<HostEvent>(
      onListen: () {
        final watch = watchLimit == null
            ? null
            : _Watch(watchLimit, clock.now().add(watchLimit));
        Future<void> one(HostPlan p) async {
          final state = await _HostRun(
            this,
            p,
            controls[p.host.id]!,
            events.add,
            watch,
          ).run();
          if (watch == null || watch.stopReason != null) return;
          if (state == FinalState.wrongPassphrase ||
              state == FinalState.hostKeyMismatch) {
            watch.stopReason =
                'the watch ended: ${p.host.name} reported ${state.label}';
            for (final c in controls.values) {
              c.cancel();
            }
          }
        }

        final done = finished = Future.wait([
          for (final p in plans) one(p),
        ]).whenComplete(() => _runs.remove(controls));
        unawaited(done.then((_) => events.close()));
      },
      onCancel: () {
        for (final c in controls.values) {
          c.cancel();
        }
        return finished;
      },
    );
    return events.stream;
  }

  void cancel() {
    for (final run in _runs) {
      for (final c in run.values) {
        c.cancel();
      }
    }
    _runs.clear();
  }

  void cancelHost(String hostId) {
    for (final run in _runs) {
      run[hostId]?.cancel();
    }
  }
}

final class _Watch {
  _Watch(this.limit, this.end);

  final Duration limit;
  final DateTime end;

  /// Set when one host ended the watch for all.
  String? stopReason;
}

enum _Verdict { postbootKey, mismatch, unpinned, declined }

final class _Gate {
  _Verdict? verdict;
  HostKey? presented;
}

final class _Outcome {
  const _Outcome(this.state, this.message, {this.presented});

  final FinalState state;
  final String message;
  final HostKey? presented;
}

final class _HostRun implements RunLog {
  _HostRun(this.engine, this.plan, this.control, this.sink, this.watch)
    : sanitizer = SecretSanitizer(plan.secrets.allSecrets),
      pinned = plan.host.prebootKey,
      knownPost = plan.host.postbootKey;

  final UnlockEngine engine;
  final HostPlan plan;
  final RunControl control;
  final void Function(HostEvent) sink;
  final _Watch? watch;
  final SecretSanitizer sanitizer;

  HostKey? pinned;
  HostKey? knownPost;
  var _phase = HostPhase.checkingIfUp;
  var _finished = false;
  _Gate _gate = _Gate();
  String? _lastCheckNote;

  /// Pre-boot addresses already logged as not answering.
  final _silent = <Endpoint>{};
  final _connections = <SshConnection>[];

  Host get host => plan.host;
  EngineTimings get timings => engine.timings;
  DateTime get now => engine.clock.now();

  void _emit(
    String message, {
    HostPhase? phase,
    FinalState? result,
    HostKey? newPrebootKey,
    HostKey? newPostbootKey,
    HostKey? presentedKey,
  }) {
    if (phase != null) _phase = phase;
    sink(
      HostEvent(
        hostId: host.id,
        time: now,
        phase: result == null ? _phase : HostPhase.finished,
        message: sanitizer.text(message),
        result: result,
        newPrebootKey: newPrebootKey,
        newPostbootKey: newPostbootKey,
        presentedKey: presentedKey,
      ),
    );
  }

  @override
  void log(String message) => _emit(message);

  Future<FinalState> run() async {
    _Outcome outcome;
    try {
      final w = watch;
      outcome = w == null ? await _flow() : await _watchFlow(w);
    } on RunCancelled {
      outcome = _Outcome(FinalState.cancelled, watch?.stopReason ?? 'cancelled');
    } catch (e) {
      outcome = _Outcome(FinalState.error, 'unexpected error: $e');
    } finally {
      _finished = true;
      await _closeConnections();
    }
    _emit(
      outcome.message,
      result: outcome.state,
      presentedKey: outcome.presented,
    );
    return outcome.state;
  }

  Future<_Outcome> _flow() async {
    control.throwIfCancelled();
    if (host.postbootCheck != PostBootCheck.none) {
      _emit('checking ${host.postboot}', phase: HostPhase.checkingIfUp);
      if (await _postbootCheck(timings.upCheckTimeout)) {
        return const _Outcome(FinalState.alreadyUp, 'the server is already up');
      }
    }

    final deadline = now.add(host.waitTimeout);
    _emit('pinging ${host.preboot.join(', ')}', phase: HostPhase.pinging);
    SshConnection? conn;
    Endpoint? endpoint;
    while (conn == null || endpoint == null) {
      final e = await _waitForPreboot(deadline);
      if (e == null) return _prebootTimeout();
      _emit('connecting to $e', phase: HostPhase.verifyingHostKey);
      try {
        conn = await _connect(e);
        endpoint = e;
        continue;
      } on SshUnreachable catch (f) {
        if (!now.isBefore(deadline)) return _prebootTimeout();
        _emit(f.message, phase: HostPhase.waitingForPreboot);
      } on SshTimedOut catch (f) {
        if (!now.isBefore(deadline)) return _prebootTimeout();
        _emit(f.message, phase: HostPhase.waitingForPreboot);
      } on SshConnectionLost catch (f) {
        if (!now.isBefore(deadline)) return _prebootTimeout();
        _emit(f.message, phase: HostPhase.waitingForPreboot);
      } on SshFailure catch (f) {
        return _failure(f);
      }
      await control.sleep(timings.pollInitial);
    }

    return _unlock(conn, endpoint);
  }

  /// Armed watch: waits for the pinned pre-boot key, unlocks, and starts over.
  Future<_Outcome> _watchFlow(_Watch watch) async {
    control.throwIfCancelled();
    if (pinned == null) {
      return const _Outcome(
        FinalState.error,
        'an armed watch needs a pinned pre-boot key; unlock this host once first',
      );
    }
    var count = 0;
    var mustVanish = false;
    while (true) {
      _emit(
        'watching ${host.preboot.join(', ')} for the pre-boot key',
        phase: HostPhase.watching,
      );
      final e = await _waitForPrebootKey(watch.end, mustVanish: mustVanish);
      if (e == null) {
        return _Outcome(
          FinalState.watchEnded,
          'watch ended after ${_fmt(watch.limit)}, unlocked $count '
          '${count == 1 ? 'time' : 'times'}',
        );
      }
      mustVanish = false;
      _emit('$e presents the pre-boot key', phase: HostPhase.verifyingHostKey);
      _Outcome outcome;
      try {
        outcome = await _unlock(await _connect(e), e);
      } on SshFailure catch (f) {
        outcome = _failure(f);
      }
      await _closeConnections();
      switch (outcome.state) {
        case FinalState.unlocked:
          count++;
          _emit('${outcome.message}; unlocked $count so far');
        case FinalState.unlockedBootNotConfirmed:
          count++;
          mustVanish = true;
          _emit('${outcome.message}; unlocked $count so far');
        case FinalState.alreadyUp:
          _emit(outcome.message);
        case FinalState.error || FinalState.prebootTimeout:
          _emit('${outcome.message}; trying again');
          final left = watch.end.difference(now);
          final pause = timings.watchRetryDelay;
          if (left > Duration.zero) {
            await control.sleep(pause < left ? pause : left);
          }
        case FinalState.wrongPassphrase ||
            FinalState.hostKeyMismatch ||
            FinalState.authFailed ||
            FinalState.cancelled ||
            FinalState.watchEnded:
          return outcome;
      }
    }
  }

  /// The pre-boot address presenting the pinned key; null when [end] passes first.
  Future<Endpoint?> _waitForPrebootKey(
    DateTime end, {
    required bool mustVanish,
  }) async {
    final pin = pinned!;
    var vanished = !mustVanish;
    while (true) {
      Endpoint? seen;
      for (final e in host.preboot) {
        final open = await control.guard(
          engine.reachability.tcpOpen(e.host, e.port, timings.tcpTimeout),
        );
        if (!open) continue;
        try {
          final k = await control.guard(
            engine.ssh.probeHostKey(
              e,
              timeout: timings.bootCheckTimeout,
              legacyAlgorithms: host.legacyAlgorithms,
              preferType: pin.type,
            ),
          );
          if (pin.matches(k)) {
            seen = e;
            break;
          }
          final post = knownPost;
          if (post != null && !post.matches(k)) {
            _note('warning: $e presents $k, not the pinned pre-boot key $pin');
          }
        } on SshFailure {
          continue;
        }
      }
      if (seen == null) {
        vanished = true;
      } else if (vanished) {
        return seen;
      }
      final left = end.difference(now);
      if (left <= Duration.zero) return null;
      final pause = timings.watchPollInterval;
      await control.sleep(pause < left ? pause : left);
    }
  }

  /// Steps 5 and 6: runs the unlock command, then waits for the boot.
  Future<_Outcome> _unlock(SshConnection conn, Endpoint endpoint) async {
    final driver = engine.drivers[plan.profile.driver];
    if (driver == null) {
      return _Outcome(
        FinalState.error,
        'driver ${plan.profile.driver.id} is not available',
      );
    }
    _emit('running ${plan.profile.command}', phase: HostPhase.unlocking);
    final DriverResult result;
    try {
      result = await driver.run(
        DriverContext(
          connection: conn,
          reconnect: () => _connect(endpoint),
          profile: plan.profile,
          secrets: plan.secrets,
          log: this,
          control: control,
          timings: timings.driver,
        ),
      );
    } on SshFailure catch (f) {
      return _failure(f);
    }
    await _closeConnections();

    final disks = result.unlockedDisks;
    final unlockedNote = disks.isEmpty ? '' : ' (unlocked ${disks.join(', ')})';
    switch (result) {
      case DriverUnlocked(:final note):
        _emit(note);
        return _waitForBoot(
          host.bootTimeout,
          afterLoss: false,
          note: unlockedNote,
        );
      case DriverLostAfterPassphrase(:final disk):
        _emit('connection lost after the passphrase for $disk was sent');
        return _waitForBoot(
          timings.lostAfterPassphraseBootTimeout,
          afterLoss: true,
          note: unlockedNote,
        );
      case DriverWrongPassphrase(:final message):
        return _Outcome(FinalState.wrongPassphrase, message);
      case DriverError(:final message):
        return _Outcome(FinalState.error, '$message$unlockedNote');
    }
  }

  _Outcome _prebootTimeout() => _Outcome(
    FinalState.prebootTimeout,
    'no pre-boot SSH within ${_fmt(host.waitTimeout)}',
  );

  _Outcome _failure(SshFailure f) {
    switch (f) {
      case SshHostKeyRejected(:final presented):
        final gate = _gate;
        return switch (gate.verdict) {
          _Verdict.postbootKey => const _Outcome(
            FinalState.alreadyUp,
            'the pre-boot address presents the post-boot key; the server is already up',
          ),
          _Verdict.mismatch => _Outcome(
            FinalState.hostKeyMismatch,
            'host key mismatch: pinned $pinned, server presented ${gate.presented}',
            presented: gate.presented,
          ),
          _Verdict.unpinned => _Outcome(
            FinalState.hostKeyMismatch,
            'pre-boot host key is not pinned; server presented ${gate.presented}',
            presented: gate.presented,
          ),
          _Verdict.declined => const _Outcome(
            FinalState.cancelled,
            'new host key declined',
          ),
          null => _Outcome(
            FinalState.hostKeyMismatch,
            presented == null
                ? 'server offers no ${pinned?.type} host key (pinned $pinned)'
                : 'host key rejected: $presented',
            presented: presented,
          ),
        };
      case SshAuthFailed(:final message):
        return _Outcome(
          FinalState.authFailed,
          'login as ${host.user} rejected: $message',
        );
      default:
        return _Outcome(FinalState.error, f.message);
    }
  }

  Future<SshConnection> _connect(Endpoint e) {
    final gate = _gate = _Gate();
    final future = engine.ssh.connect(
      e,
      user: host.user,
      privateKeyPem: plan.privateKeyPem,
      policy: HostKeyPolicy(
        offerOnlyType: pinned?.type,
        verify: (k) => _verify(k, gate),
      ),
      legacyAlgorithms: host.legacyAlgorithms,
      timeout: timings.sshTimeout,
    );
    future.then((c) {
      _connections.add(c);
      if (_finished) unawaited(c.close());
    }, onError: (Object _) {}).ignore();
    return control.guard(future);
  }

  Future<bool> _verify(HostKey k, _Gate gate) async {
    final pin = pinned;
    if (pin != null && pin.matches(k)) {
      _emit('host key ok: $k', phase: HostPhase.authenticating);
      return true;
    }
    final post = knownPost;
    if (post != null && post.matches(k)) {
      gate.verdict = _Verdict.postbootKey;
      return false;
    }
    gate.presented = k;
    if (pin != null) {
      gate.verdict = _Verdict.mismatch;
      return false;
    }
    final prompt = engine.hostKeyPrompt;
    if (prompt == null) {
      gate.verdict = _Verdict.unpinned;
      return false;
    }
    _emit('new pre-boot host key $k, waiting for confirmation');
    bool ok;
    try {
      ok = await control.guard(prompt.confirm(host, k));
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      gate.verdict = _Verdict.declined;
      return false;
    }
    pinned = k;
    _emit(
      'host key accepted: $k',
      phase: HostPhase.authenticating,
      newPrebootKey: k,
    );
    return true;
  }

  Future<Endpoint?> _waitForPreboot(DateTime deadline) async {
    var interval = timings.pollInitial;
    while (true) {
      for (final e in host.preboot) {
        final open = await control.guard(
          engine.reachability.tcpOpen(e.host, e.port, timings.tcpTimeout),
        );
        if (open) {
          _silent.remove(e);
          _emit('$e answers');
          return e;
        }
        if (_silent.add(e)) _emit('$e does not answer');
      }
      if (_phase == HostPhase.pinging) {
        _emit(
          'waiting for pre-boot SSH at ${host.preboot.join(', ')}',
          phase: HostPhase.waitingForPreboot,
        );
      }
      final left = deadline.difference(now);
      if (left <= Duration.zero) return null;
      await control.sleep(interval < left ? interval : left);
      final next = interval * 1.5;
      interval = next < timings.pollMax ? next : timings.pollMax;
    }
  }

  Future<_Outcome> _waitForBoot(
    Duration timeout, {
    required bool afterLoss,
    required String note,
  }) async {
    if (host.postbootCheck == PostBootCheck.none) {
      return afterLoss
          ? _Outcome(
              FinalState.error,
              'connection lost after the passphrase was sent and no post-boot check is set$note',
            )
          : _Outcome(
              FinalState.unlockedBootNotConfirmed,
              'post-boot check is off$note',
            );
    }
    _emit('waiting for ${host.postboot}', phase: HostPhase.waitingForBoot);
    _lastCheckNote = null;
    final deadline = now.add(timeout);
    while (true) {
      if (await _postbootCheck(timings.bootCheckTimeout)) {
        return _Outcome(FinalState.unlocked, 'booted$note');
      }
      final left = deadline.difference(now);
      if (left <= Duration.zero) {
        return afterLoss
            ? _Outcome(
                FinalState.error,
                'connection lost after the passphrase was sent and the server did not boot within ${_fmt(timeout)}$note',
              )
            : _Outcome(
                FinalState.unlockedBootNotConfirmed,
                'no boot confirmation within ${_fmt(timeout)}$note',
              );
      }
      final pause = timings.bootPollInterval;
      await control.sleep(pause < left ? pause : left);
    }
  }

  /// True when the booted system answers at the post-boot address.
  Future<bool> _postbootCheck(Duration timeout) async {
    final e = host.postboot;
    switch (host.postbootCheck) {
      case PostBootCheck.none:
        return false;
      case PostBootCheck.tcp:
        final open = await control.guard(
          engine.reachability.tcpOpen(e.host, e.port, timeout),
        );
        _note(open ? '$e accepts connections' : '$e is closed');
        return open;
      case PostBootCheck.http || PostBootCheck.https:
        final url = Uri(
          scheme: host.postbootCheck.id,
          host: e.host,
          port: e.port,
          path: '/',
        );
        final ok = await control.guard(engine.bootProbe.http(url, timeout));
        _note(ok ? '$url answers' : '$url does not answer');
        return ok;
      case PostBootCheck.icmp:
        final ok = await control.guard(engine.bootProbe.ping(e.host, timeout));
        _note(
          ok ? '${e.host} answers ping' : '${e.host} does not answer ping',
        );
        return ok;
      case PostBootCheck.sshHostKey:
        final pin = pinned;
        final post = knownPost;
        if (pin == null && post == null && host.preboot.contains(e)) {
          _note(
            '$e is also a pre-boot address and no key is known to tell them apart',
          );
          return false;
        }
        final HostKey k;
        try {
          k = await control.guard(
            engine.ssh.probeHostKey(
              e,
              timeout: timeout,
              legacyAlgorithms: host.legacyAlgorithms,
              preferType: post?.type ?? pin?.type,
            ),
          );
        } on SshFailure catch (f) {
          _note(f.message);
          return false;
        }
        if (pin != null && pin.matches(k)) {
          _note('$e still presents the pre-boot key');
          return false;
        }
        if (post != null) {
          if (post.matches(k)) {
            _note('$e presents the post-boot key');
            return true;
          }
          _note(
            'warning: $e presents $k, not the recorded post-boot key $post',
          );
          return false;
        }
        knownPost = k;
        _emit('post-boot host key recorded: $k', newPostbootKey: k);
        return true;
    }
  }

  void _note(String message) {
    if (message == _lastCheckNote) return;
    _lastCheckNote = message;
    _emit(message);
  }

  Future<void> _closeConnections() async {
    final all = List.of(_connections);
    _connections.clear();
    await Future.wait([
      for (final c in all) c.close().catchError((Object _) {}),
    ]);
  }

  static String _fmt(Duration d) => d.inSeconds % 60 == 0 && d.inMinutes > 0
      ? '${d.inMinutes} min'
      : '${d.inSeconds} s';
}
