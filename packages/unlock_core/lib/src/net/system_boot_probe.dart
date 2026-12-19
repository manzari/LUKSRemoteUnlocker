import 'dart:async';
import 'dart:io';

import '../engine/ports.dart';

/// HTTP with dart:io and ping with the system's `ping` command (none on iOS, where it reports false).
final class SystemBootProbe implements BootProbe {
  const SystemBootProbe();

  // The request carries no secret and only reachability counts, so any certificate is accepted.
  @override
  Future<bool> http(Uri url, Duration timeout) async {
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = ((_) => 'DIRECT')
      ..badCertificateCallback = (_, _, _) => true;
    try {
      final request = await client.getUrl(url).timeout(timeout);
      request.followRedirects = false;
      await request.close().timeout(timeout);
      return true;
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<bool> ping(String host, Duration timeout) async {
    if (host.isEmpty || host.startsWith('-') || Platform.isIOS) return false;
    final seconds = timeout.inSeconds < 1 ? 1 : timeout.inSeconds;
    final args = Platform.isWindows
        ? ['-n', '1', '-w', '${seconds * 1000}', host]
        : ['-c', '1', '-W', Platform.isMacOS ? '${seconds * 1000}' : '$seconds', host];
    try {
      final result = await Process.run(
        'ping',
        args,
      ).timeout(timeout + const Duration(seconds: 2));
      return result.exitCode == 0;
    } on Object {
      return false;
    }
  }
}
