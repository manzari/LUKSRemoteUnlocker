import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/secret_repository.dart';
import '../../providers.dart';
import '../../scan/scan_payloads.dart';
import '../common/label_dialog.dart';
import '../common/messages.dart';
import '../common/password_fields.dart';
import '../scan/qr_scan_screen.dart';
import '../vault/unlock.dart';

/// Adds a passphrase, or with [replacing] replaces the bytes of an existing one.
class SecretFormScreen extends ConsumerStatefulWidget {
  const SecretFormScreen({super.key, this.replacing});

  final StoredSecret? replacing;

  @override
  ConsumerState<SecretFormScreen> createState() => _SecretFormScreenState();
}

class _SecretFormScreenState extends ConsumerState<SecretFormScreen> {
  final _form = GlobalKey<FormState>();
  final _label = TextEditingController();
  final _passphrase = TextEditingController();
  final _confirmation = TextEditingController();
  Uint8List? _scanned;
  bool _busy = false;
  String? _error;

  bool get _replace => widget.replacing != null;

  void _forgetScan() {
    final s = _scanned;
    s?.fillRange(0, s.length, 0);
    _scanned = null;
  }

  Future<void> _scan() async {
    final scanned = await scanQrCode<Uint8List>(
      context,
      title: 'Scan a passphrase',
      hint: 'Point the camera at the QR code of the disk passphrase.',
      onCode: (code) {
        if (looksLikePrivateKey(code)) {
          return const ScanRejected(
            'This code holds an SSH private key, not a passphrase.',
          );
        }
        final passphrase = scannedPassphrase(code);
        return passphrase == null
            ? const ScanRejected('This code is empty.')
            : ScanDone(passphrase);
      },
    );
    if (scanned == null) return;
    if (!mounted) {
      scanned.fillRange(0, scanned.length, 0);
      return;
    }
    setState(() {
      _forgetScan();
      _scanned = scanned;
      _passphrase.clear();
      _confirmation.clear();
      _error = null;
    });
  }

  @override
  void dispose() {
    _forgetScan();
    _label.dispose();
    _passphrase
      ..clear()
      ..dispose();
    _confirmation
      ..clear()
      ..dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final vault = await requireVault(
      context,
      ref,
      reason: 'The passphrase is stored encrypted in the vault.',
    );
    if (vault == null || !mounted) return;
    final scanned = _scanned;
    final bytes = scanned == null
        ? textBytes(_passphrase)
        : Uint8List.fromList(scanned);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(secretRepositoryProvider);
      if (widget.replacing case final s?) {
        await repo.replace(vault, s.id, bytes);
      } else {
        await repo.add(vault, label: _label.text, passphrase: bytes);
      }
      _passphrase.clear();
      _confirmation.clear();
      _forgetScan();
      if (mounted) Navigator.pop(context);
    } on Object catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    } finally {
      bytes.fillRange(0, bytes.length, 0);
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final taken =
        ref.watch(secretsProvider).value?.map((s) => s.label).toList() ??
        const <String>[];
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _replace ? 'Replace "${widget.replacing!.label}"' : 'Add passphrase',
        ),
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Stored and sent exactly as typed, including spaces, without a '
              'trailing newline. It is never copied to the clipboard.',
            ),
            const SizedBox(height: 16),
            if (!_replace) ...[
              TextFormField(
                key: const ValueKey('secret-label'),
                controller: _label,
                decoration: const InputDecoration(labelText: 'Label'),
                validator: (v) => validateLabel(v, taken),
              ),
              const SizedBox(height: 12),
            ],
            if (_scanned == null) ...[
              NewPasswordFields(
                password: _passphrase,
                confirmation: _confirmation,
                label: _replace ? 'New passphrase' : 'Passphrase',
                minLength: 1,
                enabled: !_busy,
              ),
              if (ref.watch(qrCameraProvider).available) ...[
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    key: const ValueKey('secret-scan'),
                    onPressed: _busy ? null : _scan,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Scan QR code'),
                  ),
                ),
              ],
            ] else
              ListTile(
                key: const ValueKey('secret-scanned'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.qr_code_2),
                title: const Text('Passphrase scanned from a QR code'),
                subtitle: const Text(
                  'It is not shown here. Reveal it after saving to check it.',
                ),
                trailing: IconButton(
                  tooltip: 'Forget scanned passphrase',
                  onPressed: _busy ? null : () => setState(_forgetScan),
                  icon: const Icon(Icons.close),
                ),
              ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _busy ? null : _save,
              child: Text(_replace ? 'Replace' : 'Save'),
            ),
            if (_busy) ...[
              const SizedBox(height: 16),
              const LinearProgressIndicator(),
            ],
            if (_error case final e?) ...[
              const SizedBox(height: 16),
              Text(
                e,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
