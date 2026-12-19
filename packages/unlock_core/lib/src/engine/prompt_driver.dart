import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../log/sanitizer.dart';
import 'clock.dart';
import 'ports.dart';
import 'unlock_driver.dart';

/// Runs the command in a pseudo-terminal and types the passphrase at each prompt the profile's pattern finds.
///
/// A second prompt for the same disk counts as a rejected passphrase; it is never answered twice.
final class PromptDriver implements UnlockDriver {
  const PromptDriver();

  static final _escapes = RegExp(
    '\x1b\\[[0-9;?]*[ -/]*[@-~]|\x1b\\][^\x07]*\x07|\r',
  );

  @override
  Future<DriverResult> run(DriverContext ctx) async {
    final profile = ctx.profile;
    final problems = profile.validate();
    if (problems.isNotEmpty) {
      return DriverError(const [], 'profile ${profile.name}: ${problems.first}');
    }
    final prompt = RegExp(profile.promptRegex!);
    final success = _optional(profile.successRegex);
    final failure = _optional(profile.failureRegex);
    final t = ctx.timings;
    final control = ctx.control;

    final ExecSession session;
    try {
      session = await control.guard(
        ctx.connection.exec(profile.command, pty: true),
        timeout: t.execTimeout,
      );
    } on SshFailure catch (e) {
      return DriverError(const [], 'could not start the unlock command: $e');
    } on RunTimeout {
      return const DriverError(
        [],
        'no answer when starting the unlock command',
      );
    }

    // Unsanitized, only matched against the patterns; the log gets the sanitized copy.
    var text = '';
    var scanned = 0;
    var closed = false;
    var exited = false;
    int? code;
    var wake = Completer<void>();
    void poke() {
      if (!wake.isCompleted) wake.complete();
    }

    final log = _OutputLog(
      SecretSanitizer(ctx.secrets.allSecrets).newStream(),
      ctx.log,
    );
    void onData(Uint8List chunk) {
      text += utf8.decode(chunk, allowMalformed: true).replaceAll(_escapes, '');
      if (text.length > 65536) {
        final cut = text.length - 16384;
        text = text.substring(cut);
        scanned = scanned > cut ? scanned - cut : 0;
      }
      log.add(chunk);
      poke();
    }

    final outSub = session.stdout.listen(
      onData,
      onError: (Object _) {},
      onDone: () {
        closed = true;
        poke();
      },
    );
    final errSub = session.stderr.listen(onData, onError: (Object _) {});
    unawaited(
      session.exitCode.then(
        (c) {
          code = c;
          exited = true;
          poke();
        },
        onError: (Object _) {
          exited = true;
          poke();
        },
      ),
    );

    final answered = <String>[];
    var timedOut = false;
    var succeeded = false;
    try {
      while (true) {
        final fresh = text.substring(scanned);
        final bad = failure?.firstMatch(fresh);
        if (bad != null) {
          return DriverWrongPassphrase(
            answered.isEmpty ? answered : answered.sublist(0, answered.length - 1),
            _lineAt(text, scanned + bad.start),
          );
        }
        // The command is left to finish: its last steps may be what lets the boot go on.
        if (success != null && !succeeded && success.hasMatch(fresh)) {
          succeeded = true;
          scanned = text.length;
          continue;
        }
        final asked = prompt.firstMatch(fresh);
        if (asked != null) {
          scanned += asked.end;
          log.flush();
          final name = asked.groupCount >= 1 ? asked[1]?.trim() : null;
          final disk = name == null || name.isEmpty ? 'disk' : name;
          if (answered.contains(disk)) {
            return DriverWrongPassphrase(
              answered.where((d) => d != disk).toList(),
              'the server asked for the passphrase of $disk again',
            );
          }
          if (answered.length >= t.maxRounds) {
            return DriverError(
              answered,
              'stopped after ${t.maxRounds} passphrase prompts',
            );
          }
          ctx.log.log('$disk: sending passphrase');
          answered.add(disk);
          session.write(ctx.secrets.passphraseFor(disk));
          session.write(Uint8List.fromList(const [0x0a]));
          continue;
        }
        if (closed) break;
        wake = Completer<void>();
        try {
          await control.guard(
            wake.future,
            timeout: exited ? const Duration(seconds: 2) : t.execTimeout,
          );
        } on RunTimeout {
          timedOut = !exited;
          break;
        }
      }
    } on RunCancelled {
      rethrow;
    } catch (e) {
      return answered.isEmpty
          ? DriverError(const [], 'the unlock command failed: $e')
          : DriverUnlocked(answered, 'the connection ended after the passphrase');
    } finally {
      log.close();
      unawaited(outSub.cancel());
      unawaited(errSub.cancel());
      try {
        session.close();
      } catch (_) {}
    }

    if (succeeded) {
      return DriverUnlocked(answered, 'the server reported success');
    }
    final wait = '${t.execTimeout.inSeconds} s';
    if (answered.isEmpty) {
      if (timedOut) {
        return DriverError(const [], 'no passphrase prompt within $wait');
      }
      if (code == 0) {
        return const DriverUnlocked([], 'no disk is waiting for a passphrase');
      }
      final last = _lastLine(text);
      return DriverError(
        const [],
        '${code == null ? 'session closed' : 'exit $code'} before a passphrase '
        'prompt${last.isEmpty ? '' : ': $last'}',
      );
    }
    if (timedOut) {
      return DriverUnlocked(answered, 'no further prompt within $wait');
    }
    if (code == null) {
      return DriverUnlocked(
        answered,
        'the server closed the session after the passphrase',
      );
    }
    if (code == 0) return DriverUnlocked(answered, 'the unlock command ended');
    final last = _lastLine(text);
    return DriverError(
      answered.sublist(0, answered.length - 1),
      'exit $code after the passphrase${last.isEmpty ? '' : ': $last'}',
    );
  }

  static RegExp? _optional(String? pattern) =>
      pattern == null || pattern.isEmpty ? null : RegExp(pattern);

  static String _lineAt(String text, int offset) {
    final start = text.lastIndexOf('\n', offset) + 1;
    final end = text.indexOf('\n', offset);
    return text.substring(start, end < 0 ? text.length : end).trim();
  }

  static String _lastLine(String text) {
    final lines = text.split('\n').where((l) => l.trim().isNotEmpty);
    return lines.isEmpty ? '' : lines.last.trim();
  }
}

/// Logs sanitized output line by line; [flush] also logs a line still without its newline.
final class _OutputLog {
  _OutputLog(this._sanitizer, this._log);

  final StreamSanitizer _sanitizer;
  final RunLog _log;
  final _partial = <int>[];

  void add(Uint8List chunk) => _feed(_sanitizer.add(chunk));

  void flush() {
    if (_partial.isEmpty) return;
    _emit(List.of(_partial));
    _partial.clear();
  }

  void close() {
    _feed(_sanitizer.close());
    flush();
  }

  void _feed(List<int> bytes) {
    for (final b in bytes) {
      if (b == 0x0a) {
        _emit(List.of(_partial));
        _partial.clear();
      } else {
        _partial.add(b);
      }
    }
  }

  void _emit(List<int> bytes) {
    final line = utf8
        .decode(bytes, allowMalformed: true)
        .replaceAll(PromptDriver._escapes, '');
    if (line.trim().isNotEmpty) _log.log('output: ${line.trimRight()}');
  }
}
