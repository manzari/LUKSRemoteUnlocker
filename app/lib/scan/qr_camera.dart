import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/widgets.dart';

import 'qr_decoder.dart';

/// Why the camera cannot be used, with a message fit for the UI.
final class QrCameraException implements Exception {
  const QrCameraException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The camera behind the in-app QR code scanner.
abstract interface class QrCamera {
  /// False where the app has no scanner (Linux desktop).
  bool get available;

  /// Asks for the camera permission on first use; throws a [QrCameraException].
  Future<QrCameraSession> open();
}

abstract interface class QrCameraSession {
  /// Grey frames, delivered while someone listens. No frame is ever stored.
  Stream<LumaFrame> get frames;

  Widget buildPreview();

  Future<void> close();
}

final class PluginQrCamera implements QrCamera {
  const PluginQrCamera();

  @override
  bool get available => Platform.isAndroid || Platform.isIOS;

  @override
  Future<QrCameraSession> open() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw const QrCameraException('This device has no camera.');
      }
      final camera =
          cameras
              .where((c) => c.lensDirection == CameraLensDirection.back)
              .firstOrNull ??
          cameras.first;
      // In yuv420 the first plane is the grey image on Android and iOS alike.
      final controller = CameraController(
        camera,
        ResolutionPreset.veryHigh,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      try {
        await controller.initialize();
      } on Object {
        await controller.dispose();
        rethrow;
      }
      return _PluginSession(controller);
    } on CameraException catch (e) {
      throw QrCameraException(_describe(e));
    }
  }

  static String _describe(CameraException e) => switch (e.code) {
    'CameraAccessDenied' ||
    'CameraAccessDeniedWithoutPrompt' ||
    'CameraAccessRestricted' =>
      'The app is not allowed to use the camera. Allow the camera in the '
          'system settings of the app to scan a QR code.',
    _ => 'The camera could not be started.',
  };
}

final class _PluginSession implements QrCameraSession {
  _PluginSession(this._controller) {
    _frames = StreamController<LumaFrame>(
      onListen: _start,
      onCancel: _stop,
    );
  }

  final CameraController _controller;
  late final StreamController<LumaFrame> _frames;
  bool _streaming = false;
  bool _closed = false;

  @override
  Stream<LumaFrame> get frames => _frames.stream;

  @override
  Widget buildPreview() => CameraPreview(_controller);

  Future<void> _start() async {
    if (_closed || _streaming) return;
    _streaming = true;
    try {
      await _controller.startImageStream((image) {
        if (_frames.isClosed || image.planes.isEmpty) return;
        final plane = image.planes.first;
        _frames.add(
          LumaFrame(
            bytes: plane.bytes,
            width: image.width,
            height: image.height,
            rowStride: plane.bytesPerRow,
          ),
        );
      });
    } on Object catch (e) {
      _streaming = false;
      if (!_frames.isClosed) {
        _frames.addError(
          const QrCameraException('The camera could not be started.'),
        );
      }
      debugPrint('Camera image stream failed: ${e.runtimeType}');
    }
  }

  Future<void> _stop() async {
    if (!_streaming) return;
    _streaming = false;
    try {
      await _controller.stopImageStream();
    } on Object {
      // The controller is closing anyway.
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _stop();
    // Without a listener the close future never completes.
    unawaited(_frames.close());
    await _controller.dispose();
  }
}
