import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart';

/// WinZip AES primitives used by `.dzip` and AES-encrypted ZIP entries.
///
/// The layout and KDF match the WinZip AES specification (PBKDF2-HMAC-SHA1,
/// 1000 iterations, AES-CTR with a 128-bit little-endian counter starting at
/// 1). `.dzip` only adds one twist handled in the reader: the encoder appends
/// a random byte to the user's password before deriving keys.
const winZipAesIterations = 1000;

/// Derives `2 * keyLength + 2` bytes: encryption key, MAC key, password verify.
///
/// One instance can be reused for many candidate passwords of one entry: the
/// salt and desired length stay the same, only the password input changes.
/// `package:crypto`'s SHA-1/HMAC is about twice as fast here as pointycastle's
/// PBKDF2 on the Dart VM, which matters because a dzip password search may try
/// 256 candidates.
class WinZipAesKeyDeriver {
  WinZipAesKeyDeriver(this._salt, this._keyLength);

  final Uint8List _salt;
  final int _keyLength;

  Uint8List derive(Uint8List password) {
    final hmac = crypto.Hmac(crypto.sha1, password);
    final needed = _keyLength * 2 + 2;
    final blocks = (needed + 19) ~/ 20;
    final output = Uint8List(blocks * 20);
    final input = Uint8List(_salt.length + 4)..setAll(0, _salt);
    for (var block = 1; block <= blocks; block++) {
      input[_salt.length] = (block >> 24) & 0xff;
      input[_salt.length + 1] = (block >> 16) & 0xff;
      input[_salt.length + 2] = (block >> 8) & 0xff;
      input[_salt.length + 3] = block & 0xff;
      var u = hmac.convert(input).bytes;
      final t = Uint8List.fromList(u);
      for (var iteration = 1; iteration < winZipAesIterations; iteration++) {
        u = hmac.convert(u).bytes;
        for (var j = 0; j < 20; j++) {
          t[j] ^= u[j];
        }
      }
      output.setRange((block - 1) * 20, block * 20, t);
    }
    return Uint8List.sublistView(output, 0, needed);
  }
}

/// AES-CTR as WinZip defines it: only the first 16 bytes of AES(counter) are
/// used per block and the counter is a little-endian 128-bit integer starting
/// at 1. `pointycastle`'s SIC mode increments big-endian, so it is not usable.
class WinZipAesCtr {
  WinZipAesCtr(Uint8List encryptionKey)
    : _engine = AESEngine()..init(true, KeyParameter(encryptionKey)) {
    _counter[0] = 1;
  }

  final AESEngine _engine;
  final _counter = Uint8List(16);
  final _keystream = Uint8List(16);
  int _offset = 16;

  Uint8List transform(Uint8List input) {
    final output = Uint8List(input.length);
    for (var i = 0; i < input.length; i++) {
      if (_offset == _keystream.length) {
        _engine.processBlock(_counter, 0, _keystream, 0);
        _incrementCounter();
        _offset = 0;
      }
      output[i] = input[i] ^ _keystream[_offset++];
    }
    return output;
  }

  void _incrementCounter() {
    for (var i = 0; i < _counter.length; i++) {
      final next = _counter[i] + 1;
      if (next <= 0xff) {
        _counter[i] = next;
        return;
      }
      _counter[i] = 0;
    }
  }
}

bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var difference = 0;
  for (var i = 0; i < a.length; i++) {
    difference |= a[i] ^ b[i];
  }
  return difference == 0;
}
