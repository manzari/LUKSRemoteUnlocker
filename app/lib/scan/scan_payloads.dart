import 'dart:convert';
import 'dart:typed_data';

final _armor = ascii.encode('-----BEGIN ');
final _privateKey = ascii.encode('PRIVATE KEY-----');

/// True for text that starts like a PEM or OpenSSH private key.
bool looksLikePrivateKey(Uint8List code) {
  var start = 0;
  while (start < code.length && _isSpace(code[start])) {
    start++;
  }
  if (!_matchesAt(code, start, _armor)) return false;
  final lineEnd = code.indexOf(0x0a, start);
  final end = (lineEnd < 0 ? code.length : lineEnd) - _privateKey.length;
  for (var i = start + _armor.length; i <= end; i++) {
    if (_matchesAt(code, i, _privateKey)) return true;
  }
  return false;
}

/// The passphrase a scanned code holds: its bytes without one trailing line break.
///
/// A code made from a file usually ends with the line break of that file.
/// Null when nothing is left.
Uint8List? scannedPassphrase(Uint8List code) {
  var end = code.length;
  if (end > 0 && code[end - 1] == 0x0a) {
    end--;
    if (end > 0 && code[end - 1] == 0x0d) end--;
  }
  return end == 0 ? null : Uint8List.fromList(code.sublist(0, end));
}

bool _isSpace(int byte) =>
    byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d;

bool _matchesAt(Uint8List bytes, int at, List<int> pattern) {
  if (at < 0 || at + pattern.length > bytes.length) return false;
  for (var i = 0; i < pattern.length; i++) {
    if (bytes[at + i] != pattern[i]) return false;
  }
  return true;
}
