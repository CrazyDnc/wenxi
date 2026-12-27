import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:path/path.dart' as p;

import '../core/json.dart';
import 'archive_errors.dart';
import 'archive_format.dart';

/// One compression job's inputs. Only plain values travel to the worker.
class ArchiveCompressionRequest {
  const ArchiveCompressionRequest({
    required this.sourcePath,
    required this.parentDirectory,
    required this.targetName,
    required this.format,
  });

  final String sourcePath;
  final String parentDirectory;

  /// Preferred output name. A ` (2)` suffix is added when it already exists.
  final String targetName;
  final ArchiveFormat format;
}

class ArchiveCompressionProgress {
  const ArchiveCompressionProgress({
    required this.filesDone,
    required this.filesTotal,
    required this.bytesDone,
    required this.bytesTotal,
    required this.currentName,
  });

  final int filesDone;
  final int filesTotal;
  final int bytesDone;
  final int bytesTotal;
  final String currentName;
}

class ArchiveCompressionResult {
  const ArchiveCompressionResult({
    required this.path,
    required this.files,
    required this.skipped,
    required this.bytes,
  });

  final String path;
  final int files;
  final int skipped;
  final int bytes;
}

class ArchiveCompressionCancelled implements Exception {
  const ArchiveCompressionCancelled();

  @override
  String toString() => '已取消压缩';
}

/// Derives the preferred archive name for `压缩` in the current directory.
String archiveCompressionName(String sourceName, ArchiveFormat format) =>
    '$sourceName.${format == ArchiveFormat.dzip ? 'dzip' : 'zip'}';

class _CompressionEntry {
  const _CompressionEntry({
    required this.path,
    required this.archiveName,
    required this.isDirectory,
    required this.size,
    required this.modified,
  });

  final String path;
  final String archiveName;
  final bool isDirectory;
  final int size;
  final DateTime modified;
}

class _WrittenEntry {
  const _WrittenEntry({
    required this.archiveName,
    required this.flags,
    required this.method,
    required this.time,
    required this.date,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localOffset,
    required this.externalAttributes,
  });

  final String archiveName;
  final int flags, method, time, date, crc32;
  final int compressedSize, uncompressedSize, localOffset;
  final int externalAttributes;
}

/// Runs one ZIP/DZIP compression on the calling isolate.
///
/// ZIP-family records are written directly with the selected record
/// signatures. In particular, DZIP is never produced by replacing `PK` bytes
/// in a finished ZIP: compressed payloads can contain those bytes themselves.
Future<ArchiveCompressionResult> runArchiveCompression(
  ArchiveCompressionRequest request, {
  required void Function(ArchiveCompressionProgress progress) onProgress,
  required bool Function() isCancelled,
}) async {
  if (request.format != ArchiveFormat.zip &&
      request.format != ArchiveFormat.dzip) {
    throw const ArchiveUnsupportedException('只支持压缩为 ZIP 或 DZIP');
  }
  final sourceType = await FileSystemEntity.type(
    request.sourcePath,
    followLinks: false,
  );
  if (sourceType == FileSystemEntityType.notFound) {
    throw const AppException('要压缩的文件不存在');
  }
  if (sourceType == FileSystemEntityType.link) {
    throw const AppException('不能压缩符号链接');
  }
  if (sourceType != FileSystemEntityType.file &&
      sourceType != FileSystemEntityType.directory) {
    throw const AppException('不支持压缩这种文件');
  }
  final parent = Directory(request.parentDirectory);
  if (await FileSystemEntity.type(parent.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw const AppException('目标文件夹不存在');
  }

  final sourceName = p.basename(request.sourcePath);
  final entries = <_CompressionEntry>[];
  var skipped = 0;
  if (sourceType == FileSystemEntityType.directory) {
    final root = Directory(request.sourcePath);
    final stat = await root.stat();
    entries.add(
      _CompressionEntry(
        path: root.path,
        archiveName: '$sourceName/',
        isDirectory: true,
        size: 0,
        modified: stat.modified,
      ),
    );
    await _collectDirectory(
      root,
      sourceName,
      entries,
      isCancelled: isCancelled,
      onSkipped: (_) => skipped++,
    );
  } else {
    final file = File(request.sourcePath);
    final stat = await file.stat();
    entries.add(
      _CompressionEntry(
        path: file.path,
        archiveName: sourceName,
        isDirectory: false,
        size: stat.size,
        modified: stat.modified,
      ),
    );
  }
  if (isCancelled()) throw const ArchiveCompressionCancelled();
  final totalBytes = entries.fold<int>(
    0,
    (total, entry) => total + (entry.isDirectory ? 0 : entry.size),
  );

  final stamp =
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-'
      '${Random().nextInt(1 << 32).toRadixString(36)}';
  final temporary = File(
    p.join(parent.path, '.asterlink-compress-$stamp.part'),
  );
  final sink = temporary.openWrite();
  var sinkClosed = false;
  var committed = false;
  try {
    var offset = 0;
    var filesDone = 0;
    var bytesDone = 0;
    var lastReport = 0;
    final filesTotal = entries.where((entry) => !entry.isDirectory).length;
    final files = <_WrittenEntry>[];
    final format = request.format;

    void report(String name) {
      if (isCancelled()) return;
      onProgress(
        ArchiveCompressionProgress(
          filesDone: filesDone,
          filesTotal: filesTotal,
          bytesDone: bytesDone,
          bytesTotal: totalBytes,
          currentName: name,
        ),
      );
    }

    Future<void> write(Uint8List bytes) async {
      sink.add(bytes);
      offset += bytes.length;
    }

    for (final entry in entries) {
      if (isCancelled()) throw const ArchiveCompressionCancelled();
      final name = utf8.encode(entry.archiveName);
      if (name.length > 0xffff) {
        throw AppException('文件名过长，无法压缩：${entry.archiveName}');
      }
      final localOffset = offset;
      // Zip64 is decided before the local header is written: the uncompressed
      // size is known from stat, and deflate's worst-case expansion is bounded.
      // Entries whose data starts beyond 4GB need the 64-bit offset in the
      // central directory even when their own sizes are small.
      final zip64 =
          _deflateBound(entry.size) > 0xffffffff ||
          localOffset > 0xffffffff;
      final dateTime = _dosDateTime(entry.modified);
      final date = dateTime.$1, time = dateTime.$2;
      final externalAttributes = entry.isDirectory ? 0x41ed0010 : 0x81a40000;
      final flags = entry.isDirectory ? 0x0800 : 0x0800 | 0x0008;
      final method = entry.isDirectory ? 0 : 8;

      if (entry.isDirectory) {
        await write(
          _localHeader(
            format: format,
            name: name,
            flags: flags,
            method: method,
            time: time,
            date: date,
            crc32: 0,
            compressedSize: 0,
            uncompressedSize: 0,
            zip64: zip64,
          ),
        );
        files.add(
          _WrittenEntry(
            archiveName: entry.archiveName,
            flags: flags,
            method: method,
            time: time,
            date: date,
            crc32: 0,
            compressedSize: 0,
            uncompressedSize: 0,
            localOffset: localOffset,
            externalAttributes: externalAttributes,
          ),
        );
        continue;
      }

      await write(
        _localHeader(
          format: format,
          name: name,
          flags: flags,
          method: method,
          time: time,
          date: date,
          crc32: 0,
          compressedSize: 0,
          uncompressedSize: 0,
          zip64: zip64,
        ),
      );
      report(entry.archiveName);

      var crc32 = 0;
      var uncompressedSize = 0;
      final counting = _CountingSink(sink);
      final encoder = ZLibCodec(
        raw: true,
        level: 6,
      ).encoder.startChunkedConversion(counting);
      try {
        await for (final chunk in File(entry.path).openRead()) {
          if (isCancelled()) throw const ArchiveCompressionCancelled();
          encoder.add(chunk);
          crc32 = getCrc32(chunk, crc32);
          uncompressedSize += chunk.length;
          bytesDone += chunk.length;
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastReport >= 100) {
            lastReport = now;
            report(entry.archiveName);
            await sink.flush();
          }
        }
      } finally {
        encoder.close();
      }
      await sink.flush();
      final compressedSize = counting.length;
      offset += compressedSize;
      if (!zip64 &&
          (compressedSize > 0xffffffff || uncompressedSize > 0xffffffff)) {
        // Unreachable with the deflate bound above; kept as a safety net.
        throw const AppException('压缩结果超出 ZIP 记录范围');
      }
      await write(
        _dataDescriptor(
          format: format,
          crc32: crc32,
          compressedSize: compressedSize,
          uncompressedSize: uncompressedSize,
          zip64: zip64,
        ),
      );
      files.add(
        _WrittenEntry(
          archiveName: entry.archiveName,
          flags: flags,
          method: method,
          time: time,
          date: date,
          crc32: crc32,
          compressedSize: compressedSize,
          uncompressedSize: uncompressedSize,
          localOffset: localOffset,
          externalAttributes: externalAttributes,
        ),
      );
      filesDone++;
      report(entry.archiveName);
    }
    if (isCancelled()) throw const ArchiveCompressionCancelled();

    final directoryOffset = offset;
    for (final file in files) {
      await write(_centralHeader(format: format, entry: file));
    }
    final directorySize = offset - directoryOffset;
    if (files.length > 0xffff ||
        directoryOffset > 0xffffffff ||
        directorySize > 0xffffffff) {
      final zip64EocdOffset = offset;
      await write(
        _zip64EndOfCentralDirectory(
          format: format,
          entries: files.length,
          directorySize: directorySize,
          directoryOffset: directoryOffset,
        ),
      );
      await write(
        _zip64EndOfCentralDirectoryLocator(
          format: format,
          zip64EocdOffset: zip64EocdOffset,
        ),
      );
    }
    await write(
      _endOfCentralDirectory(
        format: format,
        entries: files.length > 0xffff ? 0xffff : files.length,
        directorySize: directorySize > 0xffffffff
            ? 0xffffffff
            : directorySize,
        directoryOffset: directoryOffset > 0xffffffff
            ? 0xffffffff
            : directoryOffset,
      ),
    );
    await sink.flush();
    await sink.close();
    sinkClosed = true;

    final available = await _availableArchiveName(parent, request.targetName);
    final target = File(p.join(parent.path, available));
    await temporary.rename(target.path);
    committed = true;
    return ArchiveCompressionResult(
      path: target.path,
      files: filesDone,
      skipped: skipped,
      bytes: bytesDone,
    );
  } finally {
    if (!sinkClosed) {
      try {
        await sink.close();
      } catch (_) {
        // The original write error is more useful.
      }
    }
    if (!committed) {
      try {
        if (await temporary.exists()) await temporary.delete();
      } on FileSystemException {
        // Best effort: the next start can sweep hidden `.part` leftovers.
      }
    }
  }
}

Future<void> _collectDirectory(
  Directory directory,
  String prefix,
  List<_CompressionEntry> entries, {
  required bool Function() isCancelled,
  required void Function(String name) onSkipped,
}) async {
  final children = await directory.list(followLinks: false).toList();
  children.sort(
    (a, b) => p
        .basename(a.path)
        .toLowerCase()
        .compareTo(p.basename(b.path).toLowerCase()),
  );
  for (final child in children) {
    if (isCancelled()) throw const ArchiveCompressionCancelled();
    final name = p.basename(child.path);
    if (child is Link) {
      onSkipped(name);
      continue;
    }
    final archiveName = '$prefix/$name';
    if (child is Directory) {
      final stat = await child.stat();
      entries.add(
        _CompressionEntry(
          path: child.path,
          archiveName: '$archiveName/',
          isDirectory: true,
          size: 0,
          modified: stat.modified,
        ),
      );
      await _collectDirectory(
        child,
        archiveName,
        entries,
        isCancelled: isCancelled,
        onSkipped: onSkipped,
      );
    } else if (child is File) {
      final stat = await child.stat();
      entries.add(
        _CompressionEntry(
          path: child.path,
          archiveName: archiveName,
          isDirectory: false,
          size: stat.size,
          modified: stat.modified,
        ),
      );
    } else {
      onSkipped(name);
    }
  }
}

Future<String> _availableArchiveName(Directory parent, String name) async {
  final extension = p.extension(name);
  final base = extension.isEmpty
      ? name
      : name.substring(0, name.length - extension.length);
  for (var index = 0; index < 10000; index++) {
    final candidate = index == 0 ? name : '$base (${index + 1})$extension';
    if (await FileSystemEntity.type(
          p.join(parent.path, candidate),
          followLinks: false,
        ) ==
        FileSystemEntityType.notFound) {
      return candidate;
    }
  }
  throw const AppException('同名文件过多，请更换名称');
}

class _CountingSink implements Sink<List<int>> {
  _CountingSink(this._sink);

  final IOSink _sink;
  int length = 0;

  @override
  void add(List<int> data) {
    if (data.isEmpty) return;
    _sink.add(data);
    length += data.length;
  }

  @override
  void close() {}
}

(int, int) _dosDateTime(DateTime dateTime) {
  final year = dateTime.year < 1980
      ? 1980
      : (dateTime.year > 2107 ? 2107 : dateTime.year);
  final date = ((year - 1980) << 9) | (dateTime.month << 5) | dateTime.day;
  final time =
      (dateTime.hour << 11) | (dateTime.minute << 5) | (dateTime.second ~/ 2);
  return (date, time);
}

Uint8List _u16(int value) {
  final data = ByteData(2)..setUint16(0, value, Endian.little);
  return data.buffer.asUint8List();
}

Uint8List _u32(int value) {
  final data = ByteData(4)..setUint32(0, value, Endian.little);
  return data.buffer.asUint8List();
}

Uint8List _u64(int value) {
  final data = ByteData(8)..setUint64(0, value, Endian.little);
  return data.buffer.asUint8List();
}

/// zlib's deflateBound: the worst-case raw-deflate output for [size] bytes.
int _deflateBound(int size) =>
    size + (size >> 12) + (size >> 14) + (size >> 25) + 64;

/// The Zip64 extra field (0x0001). Sizes are placeholders here: bit 3 defers
/// the real values to the data descriptor, matching common writers.
Uint8List _zip64Extra({int uncompressedSize = 0, int compressedSize = 0}) {
  final builder = BytesBuilder(copy: false)
    ..add(_u16(0x0001))
    ..add(_u16(16))
    ..add(_u64(uncompressedSize))
    ..add(_u64(compressedSize));
  return builder.takeBytes();
}

Uint8List _localHeader({
  required ArchiveFormat format,
  required List<int> name,
  required int flags,
  required int method,
  required int time,
  required int date,
  required int crc32,
  required int compressedSize,
  required int uncompressedSize,
  bool zip64 = false,
}) {
  final extra = zip64 ? _zip64Extra() : Uint8List(0);
  final builder = BytesBuilder(copy: false)
    ..add(_u32(archiveLocalFileHeaderSignature(format)))
    ..add(_u16(zip64 ? 45 : 20))
    ..add(_u16(flags))
    ..add(_u16(method))
    ..add(_u16(time))
    ..add(_u16(date))
    ..add(_u32(crc32))
    ..add(_u32(compressedSize))
    ..add(_u32(uncompressedSize))
    ..add(_u16(name.length))
    ..add(_u16(extra.length))
    ..add(name)
    ..add(extra);
  return builder.takeBytes();
}

Uint8List _dataDescriptor({
  required ArchiveFormat format,
  required int crc32,
  required int compressedSize,
  required int uncompressedSize,
  bool zip64 = false,
}) {
  final builder = BytesBuilder(copy: false)
    ..add(_u32(archiveDataDescriptorSignature(format)))
    ..add(_u32(crc32));
  if (zip64) {
    builder
      ..add(_u64(compressedSize))
      ..add(_u64(uncompressedSize));
  } else {
    builder
      ..add(_u32(compressedSize))
      ..add(_u32(uncompressedSize));
  }
  return builder.takeBytes();
}

Uint8List _centralHeader({
  required ArchiveFormat format,
  required _WrittenEntry entry,
}) {
  final name = utf8.encode(entry.archiveName);
  // Only fields that overflow their 32-bit slot get a 64-bit value in the
  // Zip64 extra, in the fixed order: uncompressed, compressed, offset.
  final usizeOverflow = entry.uncompressedSize > 0xffffffff;
  final csizeOverflow = entry.compressedSize > 0xffffffff;
  final offsetOverflow = entry.localOffset > 0xffffffff;
  final zip64 = usizeOverflow || csizeOverflow || offsetOverflow;
  final extra = BytesBuilder(copy: false);
  if (zip64) {
    extra
      ..add(_u16(0x0001))
      ..add(
        _u16(
          8 *
              ((usizeOverflow ? 1 : 0) +
                  (csizeOverflow ? 1 : 0) +
                  (offsetOverflow ? 1 : 0)),
        ),
      );
    if (usizeOverflow) extra.add(_u64(entry.uncompressedSize));
    if (csizeOverflow) extra.add(_u64(entry.compressedSize));
    if (offsetOverflow) extra.add(_u64(entry.localOffset));
  }
  final extraBytes = extra.takeBytes();
  final builder = BytesBuilder(copy: false)
    ..add(_u32(archiveCentralDirectoryHeaderSignature(format)))
    ..add(_u16((3 << 8) | (zip64 ? 45 : 20)))
    ..add(_u16(zip64 ? 45 : 20))
    ..add(_u16(entry.flags))
    ..add(_u16(entry.method))
    ..add(_u16(entry.time))
    ..add(_u16(entry.date))
    ..add(_u32(entry.crc32))
    ..add(_u32(csizeOverflow ? 0xffffffff : entry.compressedSize))
    ..add(_u32(usizeOverflow ? 0xffffffff : entry.uncompressedSize))
    ..add(_u16(name.length))
    ..add(_u16(extraBytes.length))
    ..add(_u16(0))
    ..add(_u16(0))
    ..add(_u16(0))
    ..add(_u32(entry.externalAttributes))
    ..add(_u32(offsetOverflow ? 0xffffffff : entry.localOffset))
    ..add(name)
    ..add(extraBytes);
  return builder.takeBytes();
}

Uint8List _zip64EndOfCentralDirectory({
  required ArchiveFormat format,
  required int entries,
  required int directorySize,
  required int directoryOffset,
}) {
  final builder = BytesBuilder(copy: false)
    ..add(_u32(archiveZip64EndOfCentralDirectorySignature(format)))
    // Size of this record minus the leading 12 bytes (signature + size).
    ..add(_u64(44))
    ..add(_u16((3 << 8) | 45))
    ..add(_u16(45))
    ..add(_u32(0))
    ..add(_u32(0))
    ..add(_u64(entries))
    ..add(_u64(entries))
    ..add(_u64(directorySize))
    ..add(_u64(directoryOffset));
  return builder.takeBytes();
}

Uint8List _zip64EndOfCentralDirectoryLocator({
  required ArchiveFormat format,
  required int zip64EocdOffset,
}) {
  final builder = BytesBuilder(copy: false)
    ..add(_u32(archiveZip64EndOfCentralDirectoryLocatorSignature(format)))
    ..add(_u32(0))
    ..add(_u64(zip64EocdOffset))
    ..add(_u32(1));
  return builder.takeBytes();
}

Uint8List _endOfCentralDirectory({
  required ArchiveFormat format,
  required int entries,
  required int directorySize,
  required int directoryOffset,
}) {
  final builder = BytesBuilder(copy: false)
    ..add(_u32(archiveEndOfCentralDirectorySignature(format)))
    ..add(_u16(0))
    ..add(_u16(0))
    ..add(_u16(entries))
    ..add(_u16(entries))
    ..add(_u32(directorySize))
    ..add(_u32(directoryOffset))
    ..add(_u16(0));
  return builder.takeBytes();
}

/// Runs [runArchiveCompression] in a worker isolate so deflate and hashing
/// never block the UI isolate.
class ArchiveCompression {
  ArchiveCompression({required this.request, this.onProgress});

  final ArchiveCompressionRequest request;
  final void Function(ArchiveCompressionProgress progress)? onProgress;

  late final ReceivePort _messages = ReceivePort();
  final Completer<ArchiveCompressionResult> _done =
      Completer<ArchiveCompressionResult>();
  Isolate? _isolate;
  SendPort? _control;
  bool _cancelRequested = false;
  bool _finished = false;

  Future<ArchiveCompressionResult> get result => _done.future;

  Future<ArchiveCompressionResult> start() async {
    _messages.listen(_onMessage);
    try {
      _isolate = await Isolate.spawn(_archiveCompressionWorker, <Object?>[
        request,
        _messages.sendPort,
      ], debugName: 'archive-compression');
    } catch (error, stack) {
      _finished = true;
      _messages.close();
      _done.completeError(error, stack);
    }
    return _done.future;
  }

  void cancel() {
    if (_finished) return;
    _cancelRequested = true;
    _control?.send('cancel');
  }

  void _onMessage(Object? message) {
    if (message is! List || message.isEmpty) return;
    switch (message[0]) {
      case 'ready':
        _control = message[1] as SendPort;
        if (_cancelRequested) _control!.send('cancel');
      case 'progress':
        onProgress?.call(
          ArchiveCompressionProgress(
            filesDone: message[1] as int,
            filesTotal: message[2] as int,
            bytesDone: message[3] as int,
            bytesTotal: message[4] as int,
            currentName: message[5] as String,
          ),
        );
      case 'done':
        _finish();
        _done.complete(
          ArchiveCompressionResult(
            path: message[1] as String,
            files: message[2] as int,
            skipped: message[3] as int,
            bytes: message[4] as int,
          ),
        );
      case 'cancelled':
        _finish();
        _done.completeError(const ArchiveCompressionCancelled());
      case 'error':
        _finish();
        final error = message[1];
        _done.completeError(
          error is AppException ? error : AppException(error.toString()),
        );
    }
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    _messages.close();
    _isolate?.kill(priority: Isolate.beforeNextEvent);
    _isolate = null;
  }
}

Future<void> _archiveCompressionWorker(List<Object?> arguments) async {
  final request = arguments[0] as ArchiveCompressionRequest;
  final out = arguments[1] as SendPort;
  final control = ReceivePort();
  var cancelled = false;
  control.listen((message) {
    if (message == 'cancel') cancelled = true;
  });
  out.send(<Object?>['ready', control.sendPort]);
  try {
    final result = await runArchiveCompression(
      request,
      onProgress: (progress) => out.send(<Object?>[
        'progress',
        progress.filesDone,
        progress.filesTotal,
        progress.bytesDone,
        progress.bytesTotal,
        progress.currentName,
      ]),
      isCancelled: () => cancelled,
    );
    out.send(<Object?>[
      'done',
      result.path,
      result.files,
      result.skipped,
      result.bytes,
    ]);
  } on ArchiveCompressionCancelled {
    out.send(<Object?>['cancelled']);
  } catch (error) {
    out.send(<Object?>['error', error]);
  } finally {
    control.close();
  }
}
