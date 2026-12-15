import 'dart:convert';
import 'dart:io';

const _licenseNames = ['LICENSE', 'LICENSE.md', 'LICENSE.txt', 'COPYING'];

Never _fail(String message) {
  stderr.writeln('cli_notices: $message');
  exit(1);
}

String? _readLicense(Directory dir) {
  for (final name in _licenseNames) {
    final file = File('${dir.path}/$name');
    if (file.existsSync()) return file.readAsStringSync().trimRight();
  }
  return null;
}

Map<String, Object?> _runDeps() {
  final result = Process.runSync('dart', ['pub', 'deps', '--json']);
  if (result.exitCode != 0) _fail('dart pub deps failed: ${result.stderr}');
  final out = result.stdout as String;
  return jsonDecode(out.substring(out.indexOf('{'))) as Map<String, Object?>;
}

void main(List<String> args) {
  final output = args.isEmpty ? 'build/luks-unlock.NOTICES.txt' : args.first;
  final deps = _runDeps();
  final byName = {
    for (final p in (deps['packages'] as List).cast<Map<String, Object?>>())
      p['name'] as String: p,
  };
  const root = 'unlock_cli';
  if (!byName.containsKey(root)) _fail('package $root missing from deps');

  final seen = <String>{};
  final queue = [root];
  while (queue.isNotEmpty) {
    final name = queue.removeLast();
    if (!seen.add(name)) continue;
    final entry = byName[name] ?? _fail('package $name missing from deps');
    // directDependencies leaves out the dev dependencies of workspace members.
    queue.addAll(
      (entry['directDependencies'] as List? ?? const []).cast<String>(),
    );
  }

  final config = jsonDecode(
    File('.dart_tool/package_config.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final configUri = File('.dart_tool/package_config.json').absolute.uri;
  final dirs = {
    for (final p in (config['packages'] as List).cast<Map<String, Object?>>())
      p['name'] as String: Directory.fromUri(
        configUri.resolve(p['rootUri'] as String),
      ),
  };

  final workspace = <String>{
    for (final p in byName.values)
      if (p['source'] == 'root') p['name'] as String,
  };
  final names = (seen.difference(workspace)).toList()..sort();

  final project = _readLicense(Directory('.')) ?? _fail('no LICENSE in repo');
  final sdk = File(Platform.resolvedExecutable).parent.parent;
  final sdkLicense =
      _readLicense(sdk) ?? _fail('no Dart SDK licence in ${sdk.path}');

  final buffer = StringBuffer(
    'Licences of the components compiled into luks-unlock.\n',
  );
  void section(String title, String text) {
    buffer
      ..writeln()
      ..writeln('=' * 72)
      ..writeln(title)
      ..writeln('=' * 72)
      ..writeln(text);
  }

  section('LUKS Remote Unlocker', project);
  section('Dart SDK ${_sdkVersion()}', sdkLicense);
  for (final name in names) {
    final dir = dirs[name] ?? _fail('package $name not in package_config');
    final text =
        _readLicense(dir) ?? _fail('package $name has no licence file');
    section('$name ${byName[name]!['version']}', text);
  }

  File(output).writeAsStringSync(buffer.toString());
  stdout.writeln(
    'Wrote $output (${names.length} packages: ${names.join(', ')})',
  );
}

String _sdkVersion() => Platform.version.split(' ').first;
