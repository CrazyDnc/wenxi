import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:pointycastle/export.dart' show HMac, KeyParameter, SHA1Digest;

import 'archive_contents.dart';
import 'archive_entry.dart';
import 'archive_errors.dart';
import 'archive_format.dart';
import 'dzip_crypto.dart';
import 'zip_crypto.dart';

/// Reads local ZIP and dzip archives without loading their payload into memory.
///
/// A `.dzip` is a ZIP with every record signature's `PK` replaced by `UA`
/// (see [ArchiveFormat]); this reader parses both with the same central
/// directory code and only swaps the signature constants. `.dzip` encryption is
/// WinZip AES plus a one-byte suffix appended to the user's password; see
/// `_resolvePassword`.
///
/// Scope (kept deliberately narrow for the first iOS/macOS release):
///   * methods 0 (stored) and 8 (deflate only, raw);
///   * WinZip AES entries (method 99 + 0x9901 extra field);
///   * traditional ZipCrypto entries (read-only, password prompt);
///   * Zip64 sizes, offsets and entry counts (0x0001 extra + Zip64 EOCD);
///   * no multi-volume archives or other methods.
///
/// Entry streams are sequential: do not consume two [openEntry] streams at the
/// same time on one reader (they share the random-access file handle).
class ArchiveReader implements ArchiveContents {
  ArchiveReader._(
    this._file,
    this.path,
    this.format,
    this.entries,
    this._fileLength,
  );

  final RandomAccessFile _file;
  final String path;
  @override
  final ArchiveFormat format;
  @override
  final List<ArchiveEntry> entries;
  final int _fileLength;

  final Map<ArchiveEntry, int> _dataOffsets = {};
  Uint8List? _passwordCache;

  static const _chunkSize = 64 * 1024;
  static const _maxCentralDirectoryBytes = 64 * 1024 * 1024;

  int get _localSignature => archiveLocalFileHeaderSignature(format);

  @override
  bool get hasEncryptedEntries => entries.any((e) => e.isEncrypted);

  @override
  int get totalUncompressedSize => entries
      .where((entry) => !entry.isDirectory)
      .fold(0, (total, entry) => total + entry.uncompressedSize);

  /// Opens and parses the central directory. The file handle stays open until
  /// [close]; callers must close the reader after use.
  static Future<ArchiveReader> open(String path) async {
    final file = await File(path).open();
    try {
      return await _open(file, path);
    } catch (_) {
      await file.close();
      rethrow;
    }
  }

  static Future<ArchiveReader> _open(RandomAccessFile file, String path) async {
    final length = await file.length();
    final head = await _readExactly(file, 0, math.min(4, length));
    final format = archiveFormatFromMagic(head);
    if (format == null) {
      throw const ArchiveUnsupportedException('不是支持的压缩包格式');
    }
    if (length < 22) {
      throw const ArchiveCorruptedException('这不是有效的压缩包');
    }

    // dzip may append a 64-byte footer after the EOCD. A ZIP comment can add up
    // to 65535 more; read all of that once and scan backwards for a candidate
    // whose central-directory pointer is valid.
    final tailLength = math.min(length, 22 + 0xffff + 64);
    final tail = await _readExactly(file, length - tailLength, tailLength);
    final eocdSig = archiveEndOfCentralDirectorySignature(format);
    final centralSig = archiveCentralDirectoryHeaderSignature(format);

    int? eocdAt;
    int cdOffset = 0;
    int cdSize = 0;
    int totalEntries = 0;
    for (var i = tail.length - 22; i >= 0; i--) {
      if (_u32(tail, i) != eocdSig) continue;
      final disk = _u16(tail, i + 4);
      final cdDisk = _u16(tail, i + 6);
      final entriesHere = _u16(tail, i + 8);
      final entriesTotal = _u16(tail, i + 10);
      final size = _u32(tail, i + 12);
      final offset = _u32(tail, i + 16);
      final commentLength = _u16(tail, i + 20);
      if (i + 22 + commentLength > tail.length) continue;
      if (disk != 0 || cdDisk != 0 || entriesHere != entriesTotal) continue;
      final absolute = length - tailLength + i;
      final sentinel = entriesTotal == 0xffff ||
          size == 0xffffffff ||
          offset == 0xffffffff;
      var candidateEntries = entriesTotal;
      var candidateSize = size;
      var candidateOffset = offset;
      // A Zip64 locator sits immediately before the classic EOCD. Writers may
      // emit it even without sentinel values, so parse it whenever present.
      if (absolute >= 20) {
        final locator = await _readExactly(file, absolute - 20, 20);
        if (_u32(locator, 0) ==
            archiveZip64EndOfCentralDirectoryLocatorSignature(format)) {
          if (_u32(locator, 4) != 0 || _u32(locator, 16) != 1) continue;
          final zip64Offset = _u64(locator, 8);
          if (zip64Offset + 56 > absolute) continue;
          final record = await _readExactly(file, zip64Offset, 56);
          if (_u32(record, 0) !=
              archiveZip64EndOfCentralDirectorySignature(format)) {
            continue;
          }
          if (_u64(record, 4) < 44) continue;
          if (_u32(record, 16) != 0 || _u32(record, 20) != 0) continue;
          final entriesHere64 = _u64(record, 24);
          final entriesTotal64 = _u64(record, 32);
          if (entriesHere64 != entriesTotal64) continue;
          candidateEntries = entriesTotal64;
          candidateSize = _u64(record, 40);
          candidateOffset = _u64(record, 48);
        } else if (sentinel) {
          // Sentinel values without a Zip64 record cannot be resolved.
          continue;
        }
      }
      if (candidateOffset + candidateSize > length ||
          candidateOffset + candidateSize > absolute) {
        continue;
      }
      if (candidateEntries > 0) {
        if (candidateSize < 46) continue;
        final signature = await _readExactly(file, candidateOffset, 4);
        if (_u32(signature, 0) != centralSig) continue;
      }
      eocdAt = absolute;
      cdOffset = candidateOffset;
      cdSize = candidateSize;
      totalEntries = candidateEntries;
      break;
    }
    if (eocdAt == null) {
      throw const ArchiveCorruptedException('找不到中央目录，压缩包可能已损坏');
    }
    if (cdSize > _maxCentralDirectoryBytes) {
      throw const ArchiveUnsupportedException('压缩包的条目目录过大');
    }

    final directory = await _readExactly(file, cdOffset, cdSize);
    final entries = <ArchiveEntry>[];
    var position = 0;
    for (var index = 0; index < totalEntries; index++) {
      if (position + 46 > directory.length) {
        throw const ArchiveCorruptedException('中央目录不完整');
      }
      if (_u32(directory, position) != centralSig) {
        throw const ArchiveCorruptedException('中央目录记录无效');
      }
      final versionMadeBy = _u16(directory, position + 4);
      final flags = _u16(directory, position + 8);
      final method = _u16(directory, position + 10);
      final crc = _u32(directory, position + 16);
      var compressedSize = _u32(directory, position + 20);
      var uncompressedSize = _u32(directory, position + 24);
      final nameLength = _u16(directory, position + 28);
      final extraLength = _u16(directory, position + 30);
      final commentLength = _u16(directory, position + 32);
      var diskStart = _u16(directory, position + 34);
      final externalAttributes = _u32(directory, position + 38);
      var localOffset = _u32(directory, position + 42);
      final recordLength = 46 + nameLength + extraLength + commentLength;
      if (position + recordLength > directory.length) {
        throw const ArchiveCorruptedException('中央目录记录被截断');
      }
      final nameStart = position + 46;
      final nameBytes = Uint8List.sublistView(
        directory,
        nameStart,
        nameStart + nameLength,
      );
      final name = utf8.decode(nameBytes, allowMalformed: true);
      final extraStart = nameStart + nameLength;
      final extra = Uint8List.sublistView(
        directory,
        extraStart,
        extraStart + extraLength,
      );
      ArchiveAesInfo? aes;
      var extraPosition = 0;
      while (extraPosition + 4 <= extra.length) {
        final id = _u16(extra, extraPosition);
        final size = _u16(extra, extraPosition + 2);
        extraPosition += 4;
        if (extraPosition + size > extra.length) break;
        if (id == 0x0001) {
          // Zip64: 64-bit values appear only for fields whose 32-bit slot is
          // 0xFFFFFFFF (0xFFFF for the disk number), in this fixed order.
          var valuePosition = extraPosition;
          int take(int bytes) {
            if (valuePosition + bytes > extraPosition + size) {
              throw const ArchiveCorruptedException('ZIP64 扩展字段不完整');
            }
            final start = valuePosition;
            valuePosition += bytes;
            return start;
          }

          if (uncompressedSize == 0xffffffff) {
            uncompressedSize = _u64(extra, take(8));
          }
          if (compressedSize == 0xffffffff) {
            compressedSize = _u64(extra, take(8));
          }
          if (localOffset == 0xffffffff) {
            localOffset = _u64(extra, take(8));
          }
          if (diskStart == 0xffff) {
            diskStart = _u32(extra, take(4));
          }
        }
        if (id == 0x9901) {
          if (size < 7) {
            throw const ArchiveCorruptedException('WinZip AES 参数无效');
          }
          final vendorVersion = _u16(extra, extraPosition);
          final vendorId = String.fromCharCodes(
            extra.sublist(extraPosition + 2, extraPosition + 4),
          );
          final strength = extra[extraPosition + 4];
          final actualMethod = _u16(extra, extraPosition + 5);
          if (vendorId != 'AE' || strength < 1 || strength > 3) {
            throw const ArchiveCorruptedException('WinZip AES 参数无效');
          }
          aes = ArchiveAesInfo(
            vendorVersion: vendorVersion,
            strength: strength,
            method: actualMethod,
          );
        }
        extraPosition += size;
      }

      if (compressedSize == 0xffffffff ||
          uncompressedSize == 0xffffffff ||
          localOffset == 0xffffffff ||
          diskStart == 0xffff) {
        throw const ArchiveCorruptedException('ZIP64 参数缺失，压缩包可能已损坏');
      }
      if (diskStart != 0) {
        throw const ArchiveUnsupportedException('暂不支持分卷压缩包');
      }
      final encrypted = (flags & 1) != 0;
      final ArchiveEncryption encryption;
      if (!encrypted) {
        encryption = ArchiveEncryption.none;
      } else if (method == 99) {
        if (aes == null) {
          throw const ArchiveCorruptedException('加密条目缺少 WinZip AES 参数');
        }
        encryption = ArchiveEncryption.winZipAes;
      } else {
        encryption = ArchiveEncryption.zipCrypto;
      }
      final effectiveMethod = encryption == ArchiveEncryption.winZipAes
          ? aes!.method
          : method;
      if (effectiveMethod != 0 && effectiveMethod != 8) {
        throw ArchiveUnsupportedException(
          '暂不支持这种压缩方式（${effectiveMethod == 99 ? 'AES' : effectiveMethod}）',
        );
      }
      if (encryption == ArchiveEncryption.none && aes != null) {
        throw const ArchiveCorruptedException('未加密条目带有 AES 参数');
      }
      final unixMode = externalAttributes >> 16;
      final isUnix = versionMadeBy >> 8 == 3;
      entries.add(
        ArchiveEntry(
          name: name,
          isDirectory:
              name.endsWith('/') || (isUnix && (unixMode & 0xf000) == 0x4000),
          isSymlink: isUnix && (unixMode & 0xf000) == 0xa000,
          uncompressedSize: uncompressedSize,
          compressedSize: compressedSize,
          crc32: crc,
          method: effectiveMethod,
          flags: flags,
          encryption: encryption,
          localHeaderOffset: localOffset,
          externalAttributes: externalAttributes,
          aes: aes,
        ),
      );
      position += recordLength;
    }
    if (position > directory.length) {
      throw const ArchiveCorruptedException('中央目录被截断');
    }
    return ArchiveReader._(file, path, format, entries, length);
  }

  /// The bytes of an entry after decryption and decompression.
  ///
  /// [password] is the user-supplied password. For dzip the reader recovers the
  /// encoder's appended byte itself (cached per archive). The stream validates
  /// the declared size and CRC-32 when it completes; AES also verifies HMAC.
  @override
  Stream<List<int>> openEntry(ArchiveEntry entry, {String? password}) async* {
    if (entry.isDirectory) return;
    final dataOffset = await _dataOffsetOf(entry);
    Stream<List<int>> compressed;
    if (!entry.isEncrypted) {
      compressed = _readRange(dataOffset, entry.compressedSize);
    } else if (entry.encryption == ArchiveEncryption.zipCrypto) {
      compressed = _zipCryptoStream(entry, dataOffset, password);
    } else {
      final effective = await _resolvePassword(entry, password, dataOffset);
      compressed = _decryptStream(entry, dataOffset, effective);
    }
    if (entry.method == 8) {
      compressed = _inflate(compressed);
    }
    yield* _validate(entry, compressed);
  }

  Stream<List<int>> _inflate(Stream<List<int>> input) async* {
    try {
      yield* input.transform(ZLibDecoder(raw: true));
    } on FormatException catch (error) {
      throw ArchiveCorruptedException('解压数据损坏（${error.message}）');
    }
  }

  Future<Uint8List> readEntryBytes(
    ArchiveEntry entry, {
    String? password,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in openEntry(entry, password: password)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Checks [password] against the first encrypted entry. Only AES archives
  /// encrypt; an archive without encryption accepts any password.
  Future<void> verifyPassword(String password) async {
    final first = entries.where((entry) => entry.isEncrypted).firstOrNull;
    if (first == null) return;
    final dataOffset = await _dataOffsetOf(first);
    if (first.encryption == ArchiveEncryption.zipCrypto) {
      if (!await _zipCryptoPasswordOk(first, password, dataOffset)) {
        throw const ArchivePasswordException('密码不正确');
      }
      return;
    }
    await _resolvePassword(first, password, dataOffset);
  }

  /// The header check byte: high byte of the CRC-32, or of the DOS mod time when
  /// the data-descriptor flag (bit 3) is set.
  Future<int> _zipCryptoCheckByte(ArchiveEntry entry) async {
    if ((entry.flags & 8) == 0) return (entry.crc32 >> 24) & 0xff;
    final header = await _readExactly(_file, entry.localHeaderOffset, 30);
    return (_u16(header, 10) >> 8) & 0xff;
  }

  Future<bool> _zipCryptoPasswordOk(
    ArchiveEntry entry,
    String? password,
    int dataOffset,
  ) async {
    if (password == null || password.isEmpty) return false;
    if (entry.compressedSize < 12) return false;
    final header = await _readExactly(_file, dataOffset, 12);
    final cipher = ZipCryptoCipher(utf8.encode(password));
    return cipher.checkHeader(header, await _zipCryptoCheckByte(entry));
  }

  Stream<List<int>> _zipCryptoStream(
    ArchiveEntry entry,
    int dataOffset,
    String? password,
  ) async* {
    if (password == null || password.isEmpty) {
      throw const ArchivePasswordException('压缩包已加密，请输入密码');
    }
    if (entry.compressedSize < 12) {
      throw const ArchiveCorruptedException('加密条目的长度无效');
    }
    final cipher = ZipCryptoCipher(utf8.encode(password));
    final header = await _readExactly(_file, dataOffset, 12);
    if (!cipher.checkHeader(header, await _zipCryptoCheckByte(entry))) {
      throw const ArchivePasswordException('密码不正确');
    }
    // checkHeader consumed the 12-byte header; the same cipher instance now
    // continues over the payload.
    await for (final chunk in _readRange(
      dataOffset + 12,
      entry.compressedSize - 12,
    )) {
      final bytes = chunk as Uint8List;
      final out = Uint8List(bytes.length);
      for (var i = 0; i < bytes.length; i++) {
        out[i] = cipher.decryptByte(bytes[i]);
      }
      yield out;
    }
  }

  Stream<List<int>> _validate(
    ArchiveEntry entry,
    Stream<List<int>> input,
  ) async* {
    var crc = 0;
    var total = 0;
    await for (final chunk in input) {
      crc = getCrc32(chunk, crc);
      total += chunk.length;
      if (total > entry.uncompressedSize) {
        throw const ArchiveCorruptedException('解压内容超过声明大小，压缩包可能已损坏');
      }
      yield chunk;
    }
    if (total != entry.uncompressedSize) {
      throw const ArchiveCorruptedException('解压后的大小与压缩包记录不符');
    }
    final canCheckCrc =
        !(entry.encryption == ArchiveEncryption.winZipAes &&
            entry.aes != null &&
            !entry.aes!.usesCrc32);
    if (canCheckCrc && crc != entry.crc32) {
      throw const ArchiveCorruptedException('CRC 校验失败，压缩包可能已损坏');
    }
  }

  Future<Uint8List> _resolvePassword(
    ArchiveEntry entry,
    String? password,
    int dataOffset,
  ) async {
    if (password == null || password.isEmpty) {
      throw const ArchivePasswordException('压缩包已加密，请输入密码');
    }
    final aes = entry.aes;
    if (aes == null) {
      throw const ArchiveCorruptedException('加密条目缺少 WinZip AES 参数');
    }
    final saltLength = aes.saltLength;
    final keyLength = aes.keyLength;
    final verifyOffset = dataOffset + saltLength;
    final cipherStart = verifyOffset + 2;
    final cipherLength = entry.compressedSize - saltLength - 2 - 10;
    if (cipherLength < 0) {
      throw const ArchiveCorruptedException('加密条目的长度无效');
    }
    final salt = await _readExactly(_file, dataOffset, saltLength);
    final verify = await _readExactly(_file, verifyOffset, 2);
    final auth = await _readExactly(_file, cipherStart + cipherLength, 10);
    final deriver = WinZipAesKeyDeriver(salt, keyLength);

    Future<Uint8List?> check(Uint8List candidate) async {
      final derived = deriver.derive(candidate);
      if (!constantTimeEquals(
        Uint8List.sublistView(derived, keyLength * 2, keyLength * 2 + 2),
        verify,
      )) {
        return null;
      }
      final mac = HMac(SHA1Digest(), 64)
        ..init(
          KeyParameter(
            Uint8List.fromList(derived.sublist(keyLength, keyLength * 2)),
          ),
        );
      await for (final chunk in _readRange(cipherStart, cipherLength)) {
        final bytes = chunk as Uint8List;
        mac.update(bytes, 0, bytes.length);
      }
      final digest = mac.process(Uint8List(0));
      if (!constantTimeEquals(digest.sublist(0, 10), auth)) return null;
      return candidate;
    }

    final base = Uint8List.fromList(utf8.encode(password));
    final cached = _passwordCache;
    if (cached != null) {
      final found = await check(cached);
      if (found != null) return found;
    }
    final plain = await check(base);
    if (plain != null) {
      _passwordCache = base;
      return base;
    }
    if (format == ArchiveFormat.dzip) {
      // The 解压专家 encoder appends one random byte (1..241) to the UTF-8
      // password before PBKDF2, shared by every entry of one archive. The 2-byte
      // verify field is only a filter; the 80-bit HMAC above confirms a hit.
      for (var b = 1; b <= 255; b++) {
        final candidate = Uint8List(base.length + 1)
          ..setRange(0, base.length, base)
          ..[base.length] = b;
        final found = await check(candidate);
        if (found != null) {
          _passwordCache = candidate;
          return candidate;
        }
      }
    }
    throw const ArchivePasswordException('密码不正确');
  }

  Stream<List<int>> _decryptStream(
    ArchiveEntry entry,
    int dataOffset,
    Uint8List effectivePassword,
  ) async* {
    final aes = entry.aes!;
    final saltLength = aes.saltLength;
    final keyLength = aes.keyLength;
    final derived = WinZipAesKeyDeriver(
      await _readExactly(_file, dataOffset, saltLength),
      keyLength,
    ).derive(effectivePassword);
    final cipherStart = dataOffset + saltLength + 2;
    final cipherLength = entry.compressedSize - saltLength - 2 - 10;
    if (cipherLength < 0) {
      throw const ArchiveCorruptedException('加密条目的长度无效');
    }
    final mac = HMac(SHA1Digest(), 64)
      ..init(
        KeyParameter(
          Uint8List.fromList(derived.sublist(keyLength, keyLength * 2)),
        ),
      );
    final ctr = WinZipAesCtr(Uint8List.fromList(derived.sublist(0, keyLength)));
    await for (final chunk in _readRange(cipherStart, cipherLength)) {
      final bytes = chunk as Uint8List;
      mac.update(bytes, 0, bytes.length);
      yield ctr.transform(bytes);
    }
    final auth = await _readExactly(_file, cipherStart + cipherLength, 10);
    final digest = mac.process(Uint8List(0));
    if (!constantTimeEquals(digest.sublist(0, 10), auth)) {
      throw const ArchiveCorruptedException('加密校验失败，压缩包可能已损坏');
    }
  }

  Future<int> _dataOffsetOf(ArchiveEntry entry) async {
    final cached = _dataOffsets[entry];
    if (cached != null) return cached;
    final header = await _readExactly(_file, entry.localHeaderOffset, 30);
    if (_u32(header, 0) != _localSignature) {
      throw const ArchiveCorruptedException('本地文件头无效');
    }
    final nameLength = _u16(header, 26);
    final extraLength = _u16(header, 28);
    final offset = entry.localHeaderOffset + 30 + nameLength + extraLength;
    if (offset < 0 || offset + entry.compressedSize > _fileLength) {
      throw const ArchiveCorruptedException('压缩包数据超出文件范围');
    }
    _dataOffsets[entry] = offset;
    return offset;
  }

  Stream<List<int>> _readRange(int start, int count) async* {
    var position = start;
    var remaining = count;
    while (remaining > 0) {
      await _file.setPosition(position);
      final chunk = await _file.read(math.min(_chunkSize, remaining));
      if (chunk.isEmpty) {
        throw const ArchiveCorruptedException('压缩包数据提前结束');
      }
      position += chunk.length;
      remaining -= chunk.length;
      yield chunk;
    }
  }

  @override
  Future<void> close() => _file.close();

  static Future<Uint8List> _readExactly(
    RandomAccessFile file,
    int offset,
    int length,
  ) async {
    await file.setPosition(offset);
    final output = Uint8List(length);
    var read = 0;
    while (read < length) {
      final chunk = await file.read(length - read);
      if (chunk.isEmpty) {
        throw const ArchiveCorruptedException('压缩包提前结束');
      }
      output.setRange(read, read + chunk.length, chunk);
      read += chunk.length;
    }
    return output;
  }

  static int _u16(List<int> bytes, int offset) =>
      bytes[offset] | bytes[offset + 1] << 8;

  static int _u32(List<int> bytes, int offset) =>
      bytes[offset] |
      bytes[offset + 1] << 8 |
      bytes[offset + 2] << 16 |
      bytes[offset + 3] << 24;

  static int _u64(List<int> bytes, int offset) {
    var value = 0;
    for (var i = 7; i >= 0; i--) {
      value = value * 256 + bytes[offset + i];
    }
    return value;
  }
}
