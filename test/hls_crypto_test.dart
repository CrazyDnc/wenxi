import 'dart:typed_data';

import 'package:asterlink/core/json.dart';
import 'package:asterlink/download/hls_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';

Uint8List _hex(String text) => Uint8List.fromList([
  for (var i = 0; i < text.length; i += 2)
    int.parse(text.substring(i, i + 2), radix: 16),
]);

/// Independent encryption path (pointycastle's padded cipher) used to build
/// fixtures; the decryptor under test is the manual streaming CBC impl.
Uint8List _encrypt(Uint8List key, Uint8List iv, List<int> data) {
  final cipher =
      PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
        ..init(
          true,
          PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
            ParametersWithIV(KeyParameter(key), iv),
            null,
          ),
        );
  return cipher.process(Uint8List.fromList(data));
}

Uint8List _decryptStreamed(Uint8List key, Uint8List iv, Uint8List ct, int chunk) {
  final decryptor = HlsDecryptor(key, iv);
  final out = BytesBuilder(copy: false);
  for (var i = 0; i < ct.length; i += chunk) {
    out.add(decryptor.process(ct.sublist(i, (i + chunk).clamp(0, ct.length))));
  }
  out.add(decryptor.finish());
  return out.takeBytes();
}

void main() {
  final key = _hex('2b7e151628aed2a6abf7158809cf4f3c');
  final iv = _hex('000102030405060708090a0b0c0d0e0f');

  test('streaming decrypt matches plaintext for arbitrary chunk sizes', () {
    final plain = Uint8List.fromList(List.generate(1000, (i) => i % 256));
    final ct = _encrypt(key, iv, plain);
    for (final chunk in [1, 7, 16, 17, 64, 999, ct.length]) {
      expect(_decryptStreamed(key, iv, ct, chunk), plain, reason: 'chunk=$chunk');
    }
  });

  test('fixture encryption matches the NIST AES-128-CBC first block', () {
    final plain = _hex('6bc1bee22e409f96e93d7e117393172a');
    final ct = _encrypt(key, iv, plain);
    expect(ct.sublist(0, 16), _hex('7649abac8119b246cee98e9b12e9197d'));
    expect(_decryptStreamed(key, iv, ct, 5), plain);
  });

  test('a full padding block is stripped without leaving extra bytes', () {
    final plain = Uint8List.fromList(List.generate(32, (i) => i));
    final ct = _encrypt(key, iv, plain);
    expect(ct.length, 48);
    expect(_decryptStreamed(key, iv, ct, 16), plain);
  });

  test('tampered padding fails with a clear non-retryable error', () {
    final ct = _encrypt(key, iv, List.generate(40, (i) => i));
    ct[ct.length - 1] ^= 0xff;
    final decryptor = HlsDecryptor(key, iv);
    decryptor.process(ct);
    expect(
      decryptor.finish,
      throwsA(
        isA<AppException>().having(
          (e) => e.message,
          'message',
          contains('解密失败'),
        ),
      ),
    );
  });

  test('a wrong key fails padding validation', () {
    final ct = _encrypt(key, iv, List.generate(40, (i) => i));
    final wrong = Uint8List.fromList(key)..[0] ^= 0xff;
    expect(
      () => _decryptStreamed(wrong, iv, ct, 16),
      throwsA(isA<AppException>()),
    );
  });

  test('misaligned ciphertext is rejected at finish', () {
    final ct = _encrypt(key, iv, List.generate(40, (i) => i));
    final decryptor = HlsDecryptor(key, iv);
    decryptor.process(ct.sublist(0, ct.length - 1));
    expect(
      decryptor.finish,
      throwsA(
        isA<AppException>().having(
          (e) => e.message,
          'message',
          contains('不完整'),
        ),
      ),
    );
  });

  test('an empty segment is rejected', () {
    expect(HlsDecryptor(key, iv).finish, throwsA(isA<AppException>()));
  });

  test('invalid key or iv length is rejected', () {
    expect(() => HlsDecryptor(Uint8List(15), iv), throwsA(isA<AppException>()));
    expect(() => HlsDecryptor(key, Uint8List(15)), throwsA(isA<AppException>()));
  });
}