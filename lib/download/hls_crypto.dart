import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import '../core/json.dart';

/// Streaming AES-128-CBC decryptor for HLS whole-segment encryption
/// (RFC 8216 §4.3.2.4). Ciphertext chunks may arrive in arbitrary sizes; the
/// PKCS7 padding of the final block is stripped by [finish]. One instance
/// decrypts exactly one segment and keeps only a single block in memory.
///
/// pointycastle's [PaddedBlockCipherImpl] is not used directly: its process()
/// requires block-aligned input and strips padding on every call, which is
/// wrong for a streamed segment.
class HlsDecryptor {
  HlsDecryptor(Uint8List key, Uint8List iv) {
    require(key.length == 16, 'HLS 密钥长度无效');
    require(iv.length == 16, 'HLS IV 长度无效');
    _cbc = CBCBlockCipher(AESEngine())
      ..init(false, ParametersWithIV(KeyParameter(key), iv));
  }

  late final CBCBlockCipher _cbc;
  final _carry = BytesBuilder(copy: true);

  /// The most recent decrypted block, withheld until the stream ends so its
  /// PKCS7 padding can be removed.
  Uint8List? _pending;

  /// Feed a ciphertext chunk; returns the plaintext that is safe to write
  /// (everything except the withheld final block).
  Uint8List process(Uint8List chunk) {
    _carry.add(chunk);
    final bytes = _carry.takeBytes();
    final out = BytesBuilder(copy: false);
    final block = Uint8List(16);
    var offset = 0;
    while (offset + 16 <= bytes.length) {
      _cbc.processBlock(bytes, offset, block, 0);
      offset += 16;
      if (_pending != null) out.add(_pending!);
      _pending = Uint8List.fromList(block);
    }
    if (offset < bytes.length) _carry.add(bytes.sublist(offset));
    return out.takeBytes();
  }

  /// Finish the segment: validates alignment and padding, returns the tail of
  /// the last block. Throws a non-retryable [AppException] on a bad key/IV.
  Uint8List finish() {
    require(_carry.length == 0, '视频分片数据不完整，无法解密');
    final last = _pending;
    require(last != null, '视频分片为空');
    final pad = last![15];
    require(
      pad >= 1 && pad <= 16 && last.sublist(16 - pad).every((b) => b == pad),
      '视频分片解密失败，密钥或 IV 不匹配',
    );
    _pending = null;
    return Uint8List.sublistView(last, 0, 16 - pad);
  }
}
