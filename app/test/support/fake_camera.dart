import 'dart:async';
import 'dart:typed_data';

import 'package:luks_remote_unlocker/scan/qr_camera.dart';
import 'package:luks_remote_unlocker/scan/qr_decoder.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// A camera frame that shows [content] as a QR code, [scale] pixels per module.
LumaFrame qrFrame(
  Uint8List content, {
  int scale = 4,
  bool inverted = false,
  int extraStride = 0,
}) {
  final image = QrImage(
    QrCode.fromUint8List(
      data: content,
      errorCorrectLevel: QrErrorCorrectLevel.L,
    ),
  );
  const quiet = 4;
  final side = (image.moduleCount + 2 * quiet) * scale;
  final stride = side + extraStride;
  final light = inverted ? 0x10 : 0xf0;
  final dark = inverted ? 0xf0 : 0x10;
  final bytes = Uint8List(side * stride)..fillRange(0, side * stride, light);
  for (var row = 0; row < image.moduleCount; row++) {
    for (var col = 0; col < image.moduleCount; col++) {
      if (!image.isDark(row, col)) continue;
      for (var dy = 0; dy < scale; dy++) {
        final start = ((row + quiet) * scale + dy) * stride + (col + quiet) * scale;
        bytes.fillRange(start, start + scale, dark);
      }
    }
  }
  return LumaFrame(bytes: bytes, width: side, height: side, rowStride: stride);
}

/// A camera that sees the QR codes a test holds in front of it.
final class FakeQrCamera implements QrCamera {
  @override
  bool available = true;

  /// When set, opening the camera fails with it (a denied permission).
  QrCameraException? openError;

  int opened = 0;
  int closed = 0;
  _FakeSession? _session;

  bool get isOpen => _session != null;

  @override
  Future<QrCameraSession> open() async {
    if (openError case final e?) throw e;
    opened++;
    late final _FakeSession session;
    session = _FakeSession(() {
      closed++;
      if (identical(_session, session)) _session = null;
    });
    return _session = session;
  }

  /// Shows a QR code with [content] to the open scanner.
  void show(Uint8List content) => _session!.add(qrFrame(content));

  /// Shows a frame without any code.
  void showNothing() => _session!.add(
    LumaFrame(bytes: Uint8List(64 * 64), width: 64, height: 64),
  );
}

final class _FakeSession implements QrCameraSession {
  _FakeSession(this._onClose);

  final _frames = StreamController<LumaFrame>();
  final void Function() _onClose;

  void add(LumaFrame frame) => _frames.add(frame);

  @override
  Stream<LumaFrame> get frames => _frames.stream;

  @override
  Widget buildPreview() => const SizedBox.expand(key: ValueKey('fake-preview'));

  @override
  Future<void> close() async {
    _onClose();
    unawaited(_frames.close());
  }
}
