import 'dart:isolate';
import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';

/// A grey camera frame: [height] rows of [rowStride] bytes, the first [width] of each are pixels.
final class LumaFrame {
  const LumaFrame({
    required this.bytes,
    required this.width,
    required this.height,
    int? rowStride,
  }) : rowStride = rowStride ?? width;

  final Uint8List bytes;
  final int width;
  final int height;
  final int rowStride;
}

/// The bytes of the QR code in a frame, or null when it shows none.
typedef QrDecoder = Future<Uint8List?> Function(LumaFrame frame);

/// Decoding a full camera frame takes tens of milliseconds, so it leaves the UI isolate.
Future<Uint8List?> decodeQrInIsolate(LumaFrame frame) =>
    Isolate.run(() => decodeQr(frame));

Future<Uint8List?> decodeQrInline(LumaFrame frame) async => decodeQr(frame);

/// Reads dark-on-light codes and, for terminals with a dark theme, light-on-dark ones.
Uint8List? decodeQr(LumaFrame frame) {
  if (frame.width < 21 ||
      frame.height < 21 ||
      frame.rowStride < frame.width ||
      frame.bytes.length < (frame.height - 1) * frame.rowStride + frame.width) {
    return null;
  }
  final source = _LumaSource(frame);
  return _read(source) ?? _read(InvertedLuminanceSource(source));
}

Uint8List? _read(LuminanceSource source) {
  final hints = DecodeHints()..put(DecodeHintType.tryHarder);
  try {
    final result = QRCodeReader().decode(
      BinaryBitmap(HybridBinarizer(source)),
      hints: hints,
    );
    final raw = result.rawBytes;
    final version = result.version;
    if (raw == null || version == null) return null;
    return qrPayload(raw, version);
  } on ReaderException {
    return null;
  } on Object {
    // The port also throws range and argument errors on frames that only look like a code.
    return null;
  }
}

final class _LumaSource extends LuminanceSource {
  _LumaSource(LumaFrame f) : _matrix = _compact(f), super(f.width, f.height);

  final Int8List _matrix;

  static Int8List _compact(LumaFrame f) {
    if (f.rowStride == f.width) {
      return Int8List.view(
        f.bytes.buffer,
        f.bytes.offsetInBytes,
        f.width * f.height,
      );
    }
    final out = Uint8List(f.width * f.height);
    for (var y = 0; y < f.height; y++) {
      out.setRange(y * f.width, (y + 1) * f.width, f.bytes, y * f.rowStride);
    }
    return Int8List.view(out.buffer);
  }

  @override
  Int8List getRow(int y, Int8List? row) {
    final out = row == null || row.length < width ? Int8List(width) : row;
    out.setRange(0, width, _matrix, y * width);
    return out;
  }

  @override
  Int8List getMatrix() => _matrix;
}

const _alphanumeric = r'0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:';

/// The content of a QR code as bytes, from its data codewords.
///
/// Byte segments are taken as they are, so the result does not depend on a
/// guessed character set. Null for Kanji segments and malformed data.
Uint8List? qrPayload(List<int> codewords, int version) {
  if (version < 1 || version > 40) return null;
  final bits = _Bits(codewords);
  final size = version <= 9 ? 0 : (version <= 26 ? 1 : 2);
  final out = BytesBuilder(copy: false);
  while (bits.left >= 4) {
    final mode = bits.take(4);
    switch (mode) {
      case 0x0:
        return out.takeBytes();
      case 0x1:
        final digitCount = bits.read(const [10, 12, 14][size]);
        if (digitCount == null) return null;
        var count = digitCount;
        while (count > 0) {
          final digits = count >= 3 ? 3 : count;
          final value = bits.read(const [0, 4, 7, 10][digits]);
          if (value == null || value >= const [0, 10, 100, 1000][digits]) {
            return null;
          }
          out.add(value.toString().padLeft(digits, '0').codeUnits);
          count -= digits;
        }
      case 0x2:
        final charCount = bits.read(const [9, 11, 13][size]);
        if (charCount == null) return null;
        var count = charCount;
        while (count > 0) {
          final pair = count >= 2;
          final value = bits.read(pair ? 11 : 6);
          if (value == null || value >= (pair ? 45 * 45 : 45)) return null;
          if (pair) out.addByte(_alphanumeric.codeUnitAt(value ~/ 45));
          out.addByte(_alphanumeric.codeUnitAt(value % 45));
          count -= pair ? 2 : 1;
        }
      case 0x4:
        final count = bits.read(const [8, 16, 16][size]);
        if (count == null || count * 8 > bits.left) return null;
        for (var i = 0; i < count; i++) {
          out.addByte(bits.take(8));
        }
      case 0x7:
        // The character set of the bytes that follow; the bytes stay as they are.
        final first = bits.read(8);
        if (first == null) return null;
        final more = first & 0x80 == 0 ? 0 : (first & 0xc0 == 0x80 ? 8 : 16);
        if (bits.read(more) == null) return null;
      case 0x3:
        if (bits.read(16) == null) return null;
      case 0x5:
        break;
      case 0x9:
        if (bits.read(8) == null) return null;
      default:
        return null;
    }
  }
  return out.takeBytes();
}

final class _Bits {
  _Bits(this._bytes);

  final List<int> _bytes;
  int _position = 0;

  int get left => _bytes.length * 8 - _position;

  /// Null when fewer than [count] bits are left.
  int? read(int count) => count > left ? null : take(count);

  int take(int count) {
    var value = 0;
    for (var i = 0; i < count; i++, _position++) {
      final byte = _bytes[_position >> 3] & 0xff;
      value = (value << 1) | ((byte >> (7 - (_position & 7))) & 1);
    }
    return value;
  }
}
