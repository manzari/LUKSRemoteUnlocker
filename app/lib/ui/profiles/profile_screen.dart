import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:unlock_core/unlock_core.dart';

import '../../providers.dart';
import '../common/messages.dart';

/// Read-only view of a built-in profile (with copy), editor for a custom one.
class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key, required this.profile});

  final UnlockProfile profile;

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.profile.name);
  late final _command = TextEditingController(text: widget.profile.command);
  late final _prompt = TextEditingController(text: widget.profile.promptRegex);
  late final _success = TextEditingController(
    text: widget.profile.successRegex,
  );
  late final _failure = TextEditingController(
    text: widget.profile.failureRegex,
  );
  String? _error;

  bool get _readOnly => widget.profile.builtIn;

  bool get _pty => widget.profile.driver == UnlockDriverKind.pty;

  static String? _badPattern(String? v) {
    try {
      RegExp(v ?? '');
      return null;
    } on FormatException catch (e) {
      return 'Not a valid pattern: ${e.message}';
    }
  }

  Widget _pattern(
    String key,
    TextEditingController controller,
    String label,
    String helper, {
    bool required = false,
  }) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextFormField(
      key: ValueKey(key),
      controller: controller,
      readOnly: _readOnly,
      autocorrect: false,
      enableSuggestions: false,
      style: const TextStyle(fontFamily: 'monospace'),
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        helperMaxLines: 3,
      ),
      validator: (v) => required && (v ?? '').isEmpty
          ? 'Enter a pattern'
          : _badPattern(v),
    ),
  );

  @override
  void dispose() {
    _name.dispose();
    _command.dispose();
    _prompt.dispose();
    _success.dispose();
    _failure.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    try {
      final copy = await ref
          .read(profileRepositoryProvider)
          .copy(widget.profile.id);
      if (!mounted) return;
      await Navigator.pushReplacement(
        context,
        MaterialPageRoute<void>(builder: (_) => ProfileScreen(profile: copy)),
      );
    } on Object catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    }
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    try {
      await ref
          .read(profileRepositoryProvider)
          .save(
            UnlockProfile(
              id: widget.profile.id,
              name: _name.text.trim(),
              command: _command.text.trim(),
              driver: widget.profile.driver,
              promptRegex: _pty ? _prompt.text : null,
              successRegex: _pty && _success.text.isNotEmpty
                  ? _success.text
                  : null,
              failureRegex: _pty && _failure.text.isNotEmpty
                  ? _failure.text
                  : null,
            ),
          );
      if (mounted) Navigator.pop(context);
    } on Object catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    }
  }

  Future<void> _delete() async {
    final ok = await confirm(
      context,
      title: 'Delete profile?',
      message: 'Delete "${widget.profile.name}"?',
      action: 'Delete',
      destructive: true,
    );
    if (!ok) return;
    try {
      await ref.read(profileRepositoryProvider).delete(widget.profile.id);
      if (mounted) Navigator.pop(context);
    } on Object catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(_readOnly ? widget.profile.name : 'Edit profile'),
        actions: [
          if (!_readOnly) ...[
            IconButton(
              tooltip: 'Delete profile',
              icon: const Icon(Icons.delete_outline),
              onPressed: _delete,
            ),
            TextButton(onPressed: _save, child: const Text('Save')),
          ],
        ],
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_readOnly) ...[
              Text(
                _pty
                    ? 'Built-in profiles are read-only. This one follows the '
                          'documented prompts of the system and has not been '
                          'tested on a real server yet. Copy it to change the '
                          'command or the patterns.'
                    : 'Built-in profiles are read-only. Copy this one to '
                          'change the command.',
              ),
              const SizedBox(height: 16),
            ],
            TextFormField(
              key: const ValueKey('profile-name'),
              controller: _name,
              readOnly: _readOnly,
              decoration: const InputDecoration(labelText: 'Name'),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Enter a name' : null,
            ),
            const SizedBox(height: 12),
            InputDecorator(
              decoration: InputDecoration(
                labelText: 'Driver',
                helperText: _pty
                    ? 'pty: the command runs in a terminal and the passphrase '
                          'is typed at its prompt'
                    : 'stdin: passphrase on standard input, result from the '
                          'exit code',
                helperMaxLines: 2,
              ),
              child: Text(widget.profile.driver.id),
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('profile-command'),
              controller: _command,
              readOnly: _readOnly,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                labelText: 'Command',
                helperText: _pty
                    ? 'Run on the pre-boot server in a terminal'
                    : 'Run on the pre-boot server without a terminal',
              ),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Enter a command' : null,
            ),
            if (_pty) ...[
              _pattern(
                'profile-prompt',
                _prompt,
                'Prompt pattern',
                'Regular expression that finds the passphrase prompt. Group '
                    '1, if there is one, is the disk name. A second prompt '
                    'for the same disk counts as Wrong passphrase.',
                required: true,
              ),
              _pattern(
                'profile-success',
                _success,
                'Success pattern (optional)',
                'Output that means the unlock is done.',
              ),
              _pattern(
                'profile-failure',
                _failure,
                'Failure pattern (optional)',
                'Output that means the passphrase was rejected.',
              ),
            ],
            if (_readOnly) ...[
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _copy,
                icon: const Icon(Icons.copy_all),
                label: const Text('Copy and edit'),
              ),
            ],
            if (_error case final e?) ...[
              const SizedBox(height: 16),
              Text(e, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ],
        ),
      ),
    );
  }
}
