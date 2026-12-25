import 'dart:typed_data';

/// Traditional PKZIP ("ZipCrypto") stream cipher, the legacy encryption used by
/// `zip -e` / `zip -P` and old WinZip. It is weak and kept only for reading
/// existing archives; new archives should use WinZip AES.
///
/// The cipher keeps three 32-bit keys seeded from the password. Every plaintext
/// byte updates the keys; the keystream byte is derived from the third key.
/// Decryption and encryption both feed the *plaintext* byte back into the keys.
class ZipCryptoCipher {
  ZipCryptoCipher(List<int> password) {
    for (final byte in password) {
      _update(byte);
    }
  }

  int _key0 = 0x12345678;
  int _key1 = 0x23456789;
  int _key2 = 0x34567890;

  static final Uint32List _crcTable = _buildCrcTable();

  static Uint32List _buildCrcTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var crc = i;
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
      }
      table[i] = crc;
    }
    return table;
  }

  static int _crc32Byte(int crc, int byte) =>
      (crc >> 8) ^ _crcTable[(crc ^ byte) & 0xff];

  void _update(int plainByte) {
    _key0 = _crc32Byte(_key0, plainByte);
    _key1 = (_key1 + (_key0 & 0xff)) & 0xffffffff;
    _key1 = (_key1 * 134775813 + 1) & 0xffffffff;
    _key2 = _crc32Byte(_key2, (_key1 >> 24) & 0xff);
  }

  int _keystreamByte() {
    final temp = (_key2 | 2) & 0xffff;
    return ((temp * (temp ^ 1)) >> 8) & 0xff;
  }

  /// Decrypts one ciphertext byte, advancing the keys with the plaintext.
  int decryptByte(int cipherByte) {
    final plain = cipherByte ^ _keystreamByte();
    _update(plain);
    return plain;
  }

  /// Encrypts one plaintext byte, advancing the keys with the plaintext.
  int encryptByte(int plainByte) {
    final cipher = plainByte ^ _keystreamByte();
    _update(plainByte);
    return cipher;
  }

  /// Decrypts the 12-byte encryption header and checks its final byte against
  /// [checkByte] (the high byte of the CRC-32, or of the DOS time when the
  /// data-descriptor flag is set). Returns false when the password is wrong.
  bool checkHeader(List<int> header, int checkByte) {
    if (header.length != 12) return false;
    var last = 0;
    for (final byte in header) {
      last = decryptByte(byte);
    }
    return last == checkByte;
  }
}
