import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:luks_remote_unlocker/scan/qr_decoder.dart';
import 'package:luks_remote_unlocker/scan/scan_payloads.dart';
import 'package:unlock_core/keys.dart';

import '../support/fake_camera.dart';

/// Packs (value, bit count) pairs into bytes, as a QR code stores its segments.
Uint8List bitStream(List<(int, int)> fields) {
  final bits = <int>[
    for (final (value, count) in fields)
      for (var i = count - 1; i >= 0; i--) (value >> i) & 1,
  ];
  while (bits.length % 8 != 0) {
    bits.add(0);
  }
  return Uint8List.fromList([
    for (var i = 0; i < bits.length; i += 8)
      bits.sublist(i, i + 8).fold(0, (byte, bit) => (byte << 1) | bit),
  ]);
}

void main() {
  group('decodeQr', () {
    test('reads a generated Ed25519 private key byte for byte', () {
      final key = const SshKeyService().generateEd25519(comment: 'phone');
      final decoded = decodeQr(qrFrame(key.privateKeyPem));
      expect(decoded, key.privateKeyPem);
      expect(looksLikePrivateKey(decoded!), isTrue);
    });

    test('keeps bytes that are not ASCII, valid UTF-8 or not', () {
      final utf8Text = utf8.encode('FAKE pass äöü € 123456789012 ABC');
      expect(decodeQr(qrFrame(utf8Text)), utf8Text);
      final raw = Uint8List.fromList([0xff, 0x00, 0xe4, 0x80, 0x41, 0x0a]);
      expect(decodeQr(qrFrame(raw)), raw);
    });

    test('reads a light code on a dark background', () {
      final content = utf8.encode('FAKE inverted code');
      expect(decodeQr(qrFrame(content, inverted: true)), content);
    });

    test('skips the padding at the end of each row', () {
      final content = utf8.encode('FAKE padded rows');
      expect(decodeQr(qrFrame(content, extraStride: 13)), content);
    });

    test('reads a code that is close to the size limit', () {
      final content = Uint8List.fromList([
        for (var i = 0; i < 2900; i++) 0x20 + (i * 7) % 95,
      ]);
      expect(decodeQr(qrFrame(content, scale: 3)), content);
    });

    test('a frame without a code, or a malformed frame, gives null', () {
      final empty = Uint8List(200 * 200)..fillRange(0, 200 * 200, 0x80);
      expect(
        decodeQr(LumaFrame(bytes: empty, width: 200, height: 200)),
        isNull,
      );
      expect(
        decodeQr(LumaFrame(bytes: Uint8List(10), width: 200, height: 200)),
        isNull,
      );
      expect(decodeQr(LumaFrame(bytes: Uint8List(0), width: 0, height: 0)), isNull);
    });
  });

  group('qrPayload', () {
    test('joins numeric, alphanumeric and byte segments', () {
      final stream = bitStream([
        (0x1, 4), (4, 10), (12, 10), (3, 4), // "0123"
        (0x2, 4), (3, 9), (10 * 45 + 11, 11), (36, 6), // "AB "
        (0x7, 4), (26, 8), // ECI: UTF-8
        (0x4, 4), (2, 8), (0xc3, 8), (0xa4, 8), // "ä"
        (0x0, 4),
        (0xec, 8), (0x11, 8), // padding after the terminator
      ]);
      expect(qrPayload(stream, 1), [...ascii.encode('0123AB '), 0xc3, 0xa4]);
    });

    test('uses the longer length fields of larger versions', () {
      final stream = bitStream([
        (0x4, 4), (3, 16), (0x61, 8), (0x62, 8), (0x63, 8),
        (0x1, 4), (2, 12), (42, 7),
        (0x0, 4),
      ]);
      expect(qrPayload(stream, 10), ascii.encode('abc42'));
    });

    test('refuses Kanji segments, truncated data and unknown versions', () {
      expect(qrPayload(bitStream([(0x8, 4), (1, 8), (0, 13)]), 1), isNull);
      expect(qrPayload(bitStream([(0x4, 4), (9, 8), (0x61, 8)]), 1), isNull);
      expect(qrPayload(bitStream([(0x1, 4), (3, 10), (1000, 10)]), 1), isNull);
      expect(qrPayload(bitStream([(0x0, 4)]), 41), isNull);
    });
  });

  group('scan payloads', () {
    test('looksLikePrivateKey accepts the armor of every importable format', () {
      for (final header in [
        '-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n',
        '\n  -----BEGIN RSA PRIVATE KEY-----\nAAAA\n',
        '-----BEGIN EC PRIVATE KEY-----',
      ]) {
        expect(looksLikePrivateKey(utf8.encode(header)), isTrue, reason: header);
      }
      for (final other in [
        '',
        'FAKE passphrase',
        'ssh-ed25519 AAAA comment',
        '-----BEGIN CERTIFICATE-----\nPRIVATE KEY-----',
        '{"format":"x"}',
      ]) {
        expect(looksLikePrivateKey(utf8.encode(other)), isFalse, reason: other);
      }
    });

    test('scannedPassphrase removes one trailing line break only', () {
      List<int>? pass(String text) => scannedPassphrase(utf8.encode(text));
      expect(pass('FAKE pass'), utf8.encode('FAKE pass'));
      expect(pass('FAKE pass\n'), utf8.encode('FAKE pass'));
      expect(pass('FAKE pass\r\n'), utf8.encode('FAKE pass'));
      expect(pass('FAKE pass \n\n'), utf8.encode('FAKE pass \n'));
      expect(pass(' FAKE\npass '), utf8.encode(' FAKE\npass '));
      expect(pass('\n'), isNull);
      expect(pass(''), isNull);
    });
  });
}
