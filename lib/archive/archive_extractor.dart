import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/json.dart';
import 'archive_entry.dart';
import 'archive_path_guard.dart';
import 'archive_opener.dart';

/// One extraction job's inputs. It only contains plain values so it can be sent
/// to a worker isolate; no `RandomAccessFile`, streams or callbacks travel here.
class ArchiveExtractionRequest {
  const ArchiveExtractionRequest({
    required this.archivePath,
    required this.parentDirectory,
    required this.folderName,
    this.password,
  });

  final String archivePath;

  /// The folder in which the new `<folderName>/` directory is created.
  final String parentDirectory;

  /// Preferred folder name (the archive's base name). A ` (2)` suffix is added
  /// when it already exists.
  final String folderName;
  final String? password;
}

class ArchiveExtractionProgress {
  const ArchiveExtractionProgress({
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

class ArchiveExtractionResult {
  const ArchiveExtractionResult({
    required this.directory,
    required this.files,
    required this.skipped,
    required this.bytes,
  });

  final String directory;
  final int files;

  /// Entries skipped because their names are unsafe or they are symlinks.
  final int skipped;
  final int bytes;
}

class ArchiveExtractionCancelled implements Exception {
  const ArchiveExtractionCancelled();

  @override
  String toString() => '已取消解压';
}

/// Derives the folder name shown before extraction: `照片.zip` → `照片`.
String archiveFolderNameFromPath(String archivePath) {
  var name = p.basenameWithoutExtension(archivePath).trim();
  name = name.replaceAll(RegExp(r'[\x00-\x1f\x7f/\\]'), '_').trim();
  if (name.isEmpty || name == '.' || name == '..') name = '解压文件';
  if (name.length > 120) name = name.substring(0, 120);
  return name;
}

/// Runs one extraction on the calling isolate. Everything below [staging] is
/// created by this job and deleted again on failure or cancellation; the final
/// folder only appears after every entry passed its checks (staging rename).
Future<ArchiveExtractionResult> runArchiveExtraction(
  ArchiveExtractionRequest request, {
  required void Function(ArchiveExtractionProgress progress) onProgress,
  required bool Function() isCancelled,
}) async {
  final reader = await openArchiveContents(request.archivePath);
  final parent = Directory(request.parentDirectory);
  final stamp =
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-'
      '${Random().nextInt(1 << 32).toRadixString(36)}';
  final staging = Directory(
    p.join(request.parentDirectory, '.asterlink-archive-$stamp'),
  );
  var committed = false;
  try {
    await parent.create(recursive: true);
    await staging.create();

    final files = <(ArchiveEntry, String)>[];
    final directories = <String>[];
    var skipped = 0;
    for (final entry in reader.entries) {
      final relative = archiveEntryRelativePath(entry.name);
      if (relative == null || entry.isSymlink) {
        skipped++;
        continue;
      }
      if (entry.isDirectory) {
        directories.add(relative);
      } else {
        files.add((entry, relative));
      }
    }
    final totalBytes = files.fold<int>(
      0,
      (total, item) => total + item.$1.uncompressedSize,
    );

    for (final directory in directories) {
      await Directory(p.join(staging.path, directory)).create(recursive: true);
    }

    var filesDone = 0;
    var bytesDone = 0;
    var lastReport = 0;
    void report(ArchiveExtractionProgress progress) {
      if (isCancelled()) return;
      onProgress(progress);
    }

    ArchiveExtractionProgress snapshot(String name) =>
        ArchiveExtractionProgress(
          filesDone: filesDone,
          filesTotal: files.length,
          bytesDone: bytesDone,
          bytesTotal: totalBytes,
          currentName: name,
        );

    for (final (entry, relative) in files) {
      if (isCancelled()) throw const ArchiveExtractionCancelled();
      final target = File(p.joinAll([staging.path, ...relative.split('/')]));
      await target.parent.create(recursive: true);
      report(snapshot(entry.name));
      final sink = target.openWrite();
      try {
        await for (final chunk in reader.openEntry(
          entry,
          password: request.password,
        )) {
          if (isCancelled()) throw const ArchiveExtractionCancelled();
          sink.add(chunk);
          bytesDone += chunk.length;
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastReport >= 100) {
            lastReport = now;
            report(snapshot(entry.name));
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      filesDone++;
      report(snapshot(entry.name));
    }
    if (isCancelled()) throw const ArchiveExtractionCancelled();
    final destination = await _availableDirectory(parent, request.folderName);
    await staging.rename(destination.path);
    committed = true;
    return ArchiveExtractionResult(
      directory: destination.path,
      files: filesDone,
      skipped: skipped,
      bytes: bytesDone,
    );
  } finally {
    await reader.close();
    if (!committed) {
      try {
        if (await staging.exists()) await staging.delete(recursive: true);
      } on FileSystemException {
        // Best effort: the next start sweeps `.asterlink-archive-*` leftovers.
      }
    }
  }
}

Future<Directory> _availableDirectory(Directory parent, String name) async {
  for (var index = 0; index < 10000; index++) {
    final candidate = Directory(
      p.join(parent.path, index == 0 ? name : '$name (${index + 1})'),
    );
    if (await FileSystemEntity.type(candidate.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return candidate;
    }
  }
  throw const AppException('同名文件夹过多，请更换解压位置');
}

/// Runs [runArchiveExtraction] in a worker isolate so PBKDF2 (up to 255 rounds
/// of 1000 iterations to recover a dzip password byte) and deflate never block
/// the UI isolate. Progress arrives through the main isolate's event loop.
class ArchiveExtraction {
  ArchiveExtraction({required this.request, this.onProgress});

  final ArchiveExtractionRequest request;
  final void Function(ArchiveExtractionProgress progress)? onProgress;

  late final ReceivePort _messages = ReceivePort();
  final Completer<ArchiveExtractionResult> _done =
      Completer<ArchiveExtractionResult>();
  Isolate? _isolate;
  SendPort? _control;
  bool _cancelRequested = false;
  bool _finished = false;

  Future<ArchiveExtractionResult> get result => _done.future;

  Future<ArchiveExtractionResult> start() async {
    _messages.listen(_onMessage);
    try {
      _isolate = await Isolate.spawn(_archiveExtractionWorker, <Object?>[
        request,
        _messages.sendPort,
      ], debugName: 'archive-extraction');
    } catch (error, stack) {
      _finished = true;
      _messages.close();
      _done.completeError(error, stack);
    }
    return _done.future;
  }

  /// Asks the worker to stop at its next chunk boundary. The worker deletes its
  /// staging folder before reporting cancellation.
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
          ArchiveExtractionProgress(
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
          ArchiveExtractionResult(
            directory: message[1] as String,
            files: message[2] as int,
            skipped: message[3] as int,
            bytes: message[4] as int,
          ),
        );
      case 'cancelled':
        _finish();
        _done.completeError(const ArchiveExtractionCancelled());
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

Future<void> _archiveExtractionWorker(List<Object?> arguments) async {
  final request = arguments[0] as ArchiveExtractionRequest;
  final out = arguments[1] as SendPort;
  final control = ReceivePort();
  var cancelled = false;
  control.listen((message) {
    if (message == 'cancel') cancelled = true;
  });
  out.send(<Object?>['ready', control.sendPort]);
  try {
    final result = await runArchiveExtraction(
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
      result.directory,
      result.files,
      result.skipped,
      result.bytes,
    ]);
  } on ArchiveExtractionCancelled {
    out.send(<Object?>['cancelled']);
  } catch (error) {
    out.send(<Object?>['error', error]);
  } finally {
    control.close();
  }
}
