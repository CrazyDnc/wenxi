import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../core/json.dart';
import 'archive_contents.dart';
import 'archive_entry.dart';
import 'archive_errors.dart';
import 'archive_format.dart';

/// Random-access tar reader (ustar / PAX / GNU long-name) and a tar.gz wrapper.
///
/// tar has no central directory, so opening scans 512-byte headers without
/// reading file bodies. [openEntry] then streams a single entry from its offset.
/// gzip is not seekable: a tar.gz archive is first decompressed into a temporary
/// tar file (deleted on [close], including on failure), then uses the same
/// reader. The decompressed copy needs roughly the expanded tar size of disk.
class TarArchiveReader implements ArchiveContents {
  TarArchiveReader._(
    this._file,
    this.path,
    this.format,
    this.entries,
    this._offsets,
    this._fileLength,
    this._temporaryDirectory,
  );

  final RandomAccessFile _file;
  final String path;

  @override
  final ArchiveFormat format;
  @override
  final List<ArchiveEntry> entries;
  final Map<ArchiveEntry, int> _offsets;
  final int _fileLength;
  final Directory? _temporaryDirectory;
  bool _closed = false;

  static const _block = 512;

  static Future<TarArchiveReader> open(
    String path, {
    bool compressed = false,
  }) async {
    if (!compressed) return _openFile(path, ArchiveFormat.tar, null);
    Directory? temporary;
    try {
      temporary = await Directory.systemTemp.createTemp('asterlink-tar-');
      final tar = File(p.join(temporary.path, 'archive.tar'));
      final sink = tar.openWrite();
      try {
        await sink.addStream(File(path).openRead().transform(gzip.decoder));
        await sink.flush();
      } finally {
        await sink.close();
      }
      return await _openFile(tar.path, ArchiveFormat.tarGz, temporary);
    } catch (error) {
      if (temporary != null) {
        try {
          await temporary.delete(recursive: true);
        } catch (_) {}
      }
      if (error is AppException) rethrow;
      throw const AppException('TAR.GZ 解压失败，文件可能已损坏');
    }
  }

  static Future<TarArchiveReader> _openFile(
    String path,
    ArchiveFormat format,
    Directory? temporary,
  ) async {
    final file = await File(path).open();
    try {
      final length = await file.length();
      final entries = <ArchiveEntry>[];
      final offsets = <ArchiveEntry, int>{};
      var position = 0;
      String? longName;
      final pax = <String, String>{};
      final globalPax = <String, String>{};

      while (position + _block <= length) {
        final header = await _readExactly(file, position, _block);
        if (_allZero(header)) break;
        _checkChecksum(header);
        final rawType = header[156];
        final type = String.fromCharCode(rawType == 0 ? 0x30 : rawType);
        var name = _headerString(header, 0, 100);
        final prefix = _headerString(header, 345, 155);
        var size = _tarNumber(header, 124, 12);
        if (size == null || size < 0) {
          throw const ArchiveCorruptedException('TAR 文件头损坏');
        }
        final dataOffset = position + _block;
        final padded = ((size + _block - 1) ~/ _block) * _block;
        if (dataOffset + padded > length) {
          throw const ArchiveCorruptedException('TAR 数据被截断');
        }

        if (type == 'L' ||
            type == 'K' ||
            type == 'x' ||
            type == 'X' ||
            type == 'g') {
          final data = await _readExactly(file, dataOffset, size);
          if (type == 'L') {
            longName = _nulString(data);
          } else if (type == 'g') {
            globalPax.addAll(_parsePax(data));
          } else if (type == 'x' || type == 'X') {
            pax.addAll(_parsePax(data));
          }
          position = dataOffset + padded;
          continue;
        }

        final metadata = <String, String>{...globalPax, ...pax};
        final paxSize = int.tryParse(metadata['size'] ?? '');
        if (paxSize != null && paxSize >= 0) size = paxSize;
        var entryName =
            metadata['path'] ??
            longName ??
            (prefix.isEmpty ? name : '$prefix/$name');
        name = entryName;
        if (name.isEmpty) {
          position = dataOffset + padded;
          pax.clear();
          longName = null;
          continue;
        }
        final isDirectory = type == '5' || name.endsWith('/');
        final isSymlink =
            type == '1' ||
            type == '2' ||
            type == '3' ||
            type == '4' ||
            type == '6';
        final entry = ArchiveEntry(
          name: name,
          isDirectory: isDirectory,
          isSymlink: isSymlink,
          uncompressedSize: isDirectory ? 0 : size,
          compressedSize: size,
          crc32: 0,
          method: 0,
          flags: 0,
          encryption: ArchiveEncryption.none,
          localHeaderOffset: position,
          externalAttributes: 0,
        );
        entries.add(entry);
        offsets[entry] = dataOffset;
        pax.clear();
        longName = null;
        position = dataOffset + padded;
      }
      return TarArchiveReader._(
        file,
        path,
        format,
        entries,
        offsets,
        length,
        temporary,
      );
    } catch (_) {
      await file.close();
      if (temporary != null) {
        try {
          await temporary.delete(recursive: true);
        } catch (_) {}
      }
      rethrow;
    }
  }

  @override
  bool get hasEncryptedEntries => false;

  @override
  int get totalUncompressedSize => entries
      .where((entry) => !entry.isDirectory)
      .fold(0, (total, entry) => total + entry.uncompressedSize);

  @override
  Stream<List<int>> openEntry(ArchiveEntry entry, {String? password}) async* {
    if (entry.isDirectory || entry.isSymlink) return;
    final offset = _offsets[entry];
    if (offset == null) throw const ArchiveCorruptedException('TAR 条目无效');
    var position = offset;
    var remaining = entry.uncompressedSize;
    if (position + remaining > _fileLength) {
      throw const ArchiveCorruptedException('TAR 数据超出文件范围');
    }
    while (remaining > 0) {
      await _file.setPosition(position);
      final chunk = await _file.read(math.min(64 * 1024, remaining));
      if (chunk.isEmpty) {
        throw const ArchiveCorruptedException('TAR 数据提前结束');
      }
      position += chunk.length;
      remaining -= chunk.length;
      yield chunk;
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

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _file.close();
    final temporary = _temporaryDirectory;
    if (temporary != null) {
      try {
        await temporary.delete(recursive: true);
      } catch (_) {}
    }
  }
}

Future<Uint8List> _readExactly(
  RandomAccessFile file,
  int offset,
  int length,
) async {
  await file.setPosition(offset);
  final out = Uint8List(length);
  var read = 0;
  while (read < length) {
    final chunk = await file.read(length - read);
    if (chunk.isEmpty) {
      throw const ArchiveCorruptedException('TAR 文件提前结束');
    }
    out.setRange(read, read + chunk.length, chunk);
    read += chunk.length;
  }
  return out;
}

bool _allZero(List<int> bytes) {
  for (final value in bytes) {
    if (value != 0) return false;
  }
  return true;
}

int? _tarNumber(List<int> bytes, int start, int length) {
  if (bytes[start] & 0x80 != 0) {
    var value = bytes[start] & 0x7f;
    for (var i = 1; i < length; i++) {
      value = value * 256 + bytes[start + i];
    }
    return value;
  }
  var end = start;
  while (end < start + length && bytes[end] != 0 && bytes[end] != 0x20) {
    end++;
  }
  if (end == start) return 0;
  var value = 0;
  for (var i = start; i < end; i++) {
    final c = bytes[i];
    if (c < 0x30 || c > 0x37) return null;
    value = value * 8 + (c - 0x30);
  }
  return value;
}

void _checkChecksum(List<int> header) {
  final stored = _tarNumber(header, 148, 8);
  if (stored == null) throw const ArchiveCorruptedException('TAR 校验和无效');
  var unsignedSum = 0, signedSum = 0;
  for (var i = 0; i < 512; i++) {
    final value = i >= 148 && i < 156 ? 0x20 : header[i];
    unsignedSum += value;
    signedSum += value >= 0x80 ? value - 0x100 : value;
  }
  if (stored != unsignedSum && stored != signedSum) {
    throw const ArchiveCorruptedException('TAR 校验和无效');
  }
}

String _headerString(List<int> header, int start, int length) {
  var end = start;
  while (end < start + length && header[end] != 0) {
    end++;
  }
  return utf8.decode(header.sublist(start, end), allowMalformed: true);
}

String _nulString(List<int> bytes) {
  var end = 0;
  while (end < bytes.length && bytes[end] != 0) {
    end++;
  }
  return utf8.decode(bytes.sublist(0, end), allowMalformed: true).trim();
}

Map<String, String> _parsePax(List<int> data) {
  final result = <String, String>{};
  var offset = 0;
  while (offset < data.length) {
    var space = offset;
    while (space < data.length && data[space] != 0x20) {
      space++;
    }
    final length = int.tryParse(
      ascii.decode(data.sublist(offset, space), allowInvalid: true),
    );
    if (length == null || length <= 0 || offset + length > data.length) break;
    final record = data.sublist(offset + 0, offset + length);
    final equals = record.indexOf(0x3d);
    if (equals > 0) {
      final key = utf8.decode(
        record.sublist(space - offset + 1, equals),
        allowMalformed: true,
      );
      var value = utf8.decode(record.sublist(equals + 1), allowMalformed: true);
      if (value.endsWith('\n')) value = value.substring(0, value.length - 1);
      result[key] = value;
    }
    offset += length;
  }
  return result;
}
