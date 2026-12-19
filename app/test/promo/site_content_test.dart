import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:luks_remote_unlocker/version.dart';

void main() {
  test('the setup page shows every command of docs/server-setup.md', () {
    final doc = File('../docs/server-setup.md').readAsStringSync();
    final page = File('../promo/pages/setup.md').readAsStringSync();
    final commands = [
      for (final m in RegExp(r'```sh\n(.*?)\n```', dotAll: true).allMatches(doc))
        m.group(1)!,
    ];
    expect(commands, isNotEmpty);
    for (final command in commands) {
      expect(page, contains('```sh\n$command\n```'), reason: command);
    }
  });

  test('the newest release on the site is the app version', () {
    final releases = File('../promo/releases.yml').readAsStringSync();
    final newest = RegExp(
      r'^- version: "(.+)"',
      multiLine: true,
    ).firstMatch(releases)!;
    expect(newest.group(1), appVersion);
  });
}
