/// Encryption schemes a ZIP central-directory entry can advertise.
enum ArchiveEncryption { none, winZipAes, zipCrypto }

/// Fields of the `0x9901` WinZip AES extra field.
class ArchiveAesInfo {
  const ArchiveAesInfo({
    required this.vendorVersion,
    required this.strength,
    required this.method,
  });

  /// 1 = AE-1 (real CRC-32 kept), 2 = AE-2 (CRC field zeroed, HMAC only).
  final int vendorVersion;

  /// 1 = AES-128, 2 = AES-192, 3 = AES-256.
  final int strength;

  /// The compression method applied before encryption (0 or 8 for us).
  final int method;

  int get keyLength => 8 * (strength + 1);
  int get saltLength => keyLength ~/ 2;
  bool get usesCrc32 => vendorVersion != 2;
}

/// One central-directory record. Names keep the archive's raw slash-separated
/// form; the path guard sanitises them only when extracting.
class ArchiveEntry {
  const ArchiveEntry({
    required this.name,
    required this.isDirectory,
    required this.isSymlink,
    required this.uncompressedSize,
    required this.compressedSize,
    required this.crc32,
    required this.method,
    required this.flags,
    required this.encryption,
    required this.localHeaderOffset,
    required this.externalAttributes,
    this.aes,
  });

  final String name;
  final bool isDirectory;
  final bool isSymlink;
  final int uncompressedSize;
  final int compressedSize;
  final int crc32;

  /// Effective compression method (the AES extra field's method when encrypted).
  final int method;
  final int flags;
  final ArchiveEncryption encryption;
  final int localHeaderOffset;
  final int externalAttributes;
  final ArchiveAesInfo? aes;

  bool get isEncrypted => encryption != ArchiveEncryption.none;
}
