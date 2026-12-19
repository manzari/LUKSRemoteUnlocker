import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers.dart';
import '../../scan/qr_camera.dart';
import '../../scan/qr_decoder.dart';

/// What the scanner does after a code was read.
sealed class ScanStep<T> {
  const ScanStep();
}

/// Closes the scanner with [value].
final class ScanDone<T> extends ScanStep<T> {
  const ScanDone(this.value);

  final T value;
}

/// Keeps scanning; [message] says what is still missing.
final class ScanMore<T> extends ScanStep<T> {
  const ScanMore(this.message);

  final String message;
}

/// Not a code this scan can use; keeps scanning and shows [message].
final class ScanRejected<T> extends ScanStep<T> {
  const ScanRejected(this.message);

  final String message;
}

/// Called for every code read, also when the camera sees the same code again.
///
/// The scanner overwrites the bytes after the call, so keep a copy of what is needed.
typedef ScanHandler<T> = ScanStep<T> Function(Uint8List code);

/// Opens the in-app scanner; null when it was closed without a result.
Future<T?> scanQrCode<T>(
  BuildContext context, {
  required String title,
  required String hint,
  required ScanHandler<T> onCode,
}) => Navigator.push<T>(
  context,
  MaterialPageRoute<T>(
    builder: (_) => QrScanScreen<T>(title: title, hint: hint, onCode: onCode),
  ),
);

class QrScanScreen<T> extends ConsumerStatefulWidget {
  const QrScanScreen({
    super.key,
    required this.title,
    required this.hint,
    required this.onCode,
  });

  final String title;
  final String hint;
  final ScanHandler<T> onCode;

  @override
  ConsumerState<QrScanScreen<T>> createState() => _QrScanScreenState<T>();
}

class _QrScanScreenState<T> extends ConsumerState<QrScanScreen<T>>
    with WidgetsBindingObserver {
  QrCameraSession? _session;
  StreamSubscription<LumaFrame>? _frames;
  bool _opening = false;
  bool _decoding = false;
  bool _done = false;
  String? _cameraError;
  String? _progress;
  String? _rejected;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_close());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The camera is released while the app is not visible.
    if (state == AppLifecycleState.paused) {
      unawaited(_close(rebuild: true));
    } else if (state == AppLifecycleState.resumed && _cameraError == null) {
      unawaited(_open());
    }
  }

  Future<void> _open() async {
    if (_opening || _session != null || _done) return;
    _opening = true;
    try {
      final session = await ref.read(qrCameraProvider).open();
      if (!mounted || _done) {
        await session.close();
        return;
      }
      _frames = session.frames.listen(
        _onFrame,
        onError: (Object e) {
          if (mounted) setState(() => _cameraError = _describe(e));
        },
      );
      setState(() => _session = session);
    } on Object catch (e) {
      if (mounted) setState(() => _cameraError = _describe(e));
    } finally {
      _opening = false;
    }
  }

  Future<void> _close({bool rebuild = false}) async {
    final session = _session;
    unawaited(_frames?.cancel());
    _frames = null;
    _session = null;
    // The preview of a released camera must not be built again.
    if (rebuild && mounted) setState(() {});
    await session?.close();
  }

  static String _describe(Object error) => switch (error) {
    QrCameraException(:final message) => message,
    _ => 'The camera could not be started.',
  };

  Future<void> _onFrame(LumaFrame frame) async {
    if (_decoding || _done) return;
    _decoding = true;
    try {
      final code = await ref.read(qrDecoderProvider)(frame);
      if (code == null || !mounted || _done) {
        code?.fillRange(0, code.length, 0);
        return;
      }
      final ScanStep<T> step;
      try {
        step = widget.onCode(code);
      } finally {
        code.fillRange(0, code.length, 0);
      }
      switch (step) {
        case ScanDone<T>(:final value):
          _done = true;
          unawaited(_close());
          Navigator.pop(context, value);
        case ScanMore<T>(:final message):
          if (message != _progress || _rejected != null) {
            setState(() {
              _progress = message;
              _rejected = null;
            });
          }
        case ScanRejected<T>(:final message):
          if (message != _rejected) setState(() => _rejected = message);
      }
    } on Object {
      // A frame that cannot be decoded is skipped.
    } finally {
      _decoding = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = _session;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ColoredBox(
                color: Colors.black,
                child: Center(
                  child: _cameraError != null
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            _cameraError!,
                            key: const ValueKey('scan-camera-error'),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: Colors.white,
                            ),
                          ),
                        )
                      : session == null
                      ? const CircularProgressIndicator()
                      : session.buildPreview(),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _progress ?? widget.hint,
                    key: const ValueKey('scan-hint'),
                    textAlign: TextAlign.center,
                  ),
                  if (_rejected case final r?) ...[
                    const SizedBox(height: 8),
                    Text(
                      r,
                      key: const ValueKey('scan-rejected'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ],
                  if (_cameraError != null) ...[
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Close'),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
