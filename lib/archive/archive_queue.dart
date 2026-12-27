import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/json.dart';
import 'archive_compressor.dart';
import 'archive_errors.dart';
import 'archive_extractor.dart';
import 'archive_format.dart';
import 'archive_preview.dart';

/// The user-visible kind of an archive task.
enum ArchiveTaskKind { extract, compress }

/// Lifecycle of an [ArchiveTask].
///
/// `needsPassword` tasks do not occupy the runner: the queue skips them and
/// continues with the next queued task. They become queued again after the UI
/// supplies a password through [ArchiveQueue.setPassword].
enum ArchiveTaskStatus {
  queued,
  running,
  done,
  failed,
  canceled,
  needsPassword,
}

class ArchiveTaskProgress {
  const ArchiveTaskProgress({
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

class ArchiveTaskOutcome {
  const ArchiveTaskOutcome({required this.path, this.skipped = 0});

  final String path;
  final int skipped;
}

/// Runs one queued task. [onCancel] registers the operation that stops the
/// running worker. The default implementation wraps ArchiveExtraction /
/// ArchiveCompression; tests can inject a controllable implementation.
typedef ArchiveTaskRun =
    Future<ArchiveTaskOutcome> Function(
      ArchiveTask task,
      void Function(ArchiveTaskProgress progress) onProgress,
      void Function(void Function() cancel) onCancel,
    );

typedef ArchiveFreeBytes = Future<int> Function(String path);

/// One extraction or compression request in the archive queue.
///
/// The preferred output name is intentionally not stored: it is derived from
/// the source path when the task starts, so two queued jobs that would write
/// the same folder/archive see each other's output and get a ` (2)` suffix.
class ArchiveTask {
  ArchiveTask({
    required this.id,
    required this.kind,
    required this.sourcePath,
    required this.parentDirectory,
    this.format,
    this.password,
  });

  final String id;
  final ArchiveTaskKind kind;
  final String sourcePath;
  final String parentDirectory;
  final ArchiveFormat? format;

  /// Only kept in memory while the task is active. Cleared on every terminal
  /// state and never logged.
  String? password;

  ArchiveTaskStatus status = ArchiveTaskStatus.queued;
  int filesDone = 0;
  int filesTotal = 0;
  int bytesDone = 0;
  int bytesTotal = 0;
  String currentName = '';
  String? error;
  String? resultPath;
  int skipped = 0;

  String get name => p.basename(sourcePath);

  String get actionLabel => kind == ArchiveTaskKind.extract ? '解压' : '压缩';

  bool get isActive =>
      status == ArchiveTaskStatus.queued ||
      status == ArchiveTaskStatus.running ||
      status == ArchiveTaskStatus.needsPassword;

  double? get fraction {
    if (bytesTotal > 0) return (bytesDone / bytesTotal).clamp(0.0, 1.0);
    if (filesTotal > 0) return (filesDone / filesTotal).clamp(0.0, 1.0);
    return null;
  }

  String get progressLabel {
    if (filesTotal == 0 && bytesTotal == 0) {
      return status == ArchiveTaskStatus.running
          ? '正在准备$actionLabel…'
          : '等待$actionLabel';
    }
    return '正在$actionLabel $filesDone/$filesTotal · '
        '${formatArchiveBytes(bytesDone)} / ${formatArchiveBytes(bytesTotal)}';
  }
}

class _ArchivePasswordRequired implements Exception {
  const _ArchivePasswordRequired();
}

/// FIFO queue for local extraction and compression with a configurable
/// number of concurrent workers.
///
/// Up to [concurrency] tasks run at the same time; the rest wait in order.
/// The queue is owned by AppServices (not a page), so switching tabs does not
/// cancel it; it is not persisted across app restarts. Staging cleanup and
/// name collision handling stay in the existing extraction/compression
/// workers. Lowering the limit lets already-running tasks finish.
class ArchiveQueue extends ChangeNotifier {
  ArchiveQueue({
    ArchiveTaskRun? run,
    ArchiveFreeBytes? freeBytes,
    this.spaceMarginBytes = 16 * 1024 * 1024,
    int concurrency = 1,
  }) : _run = run,
       _freeBytes = freeBytes,
       _concurrency = concurrency.clamp(1, maxConcurrency);

  /// Upper bound for simultaneous workers; each task runs in its own isolate.
  static const maxConcurrency = 8;

  final ArchiveTaskRun? _run;
  final ArchiveFreeBytes? _freeBytes;

  /// Headroom kept free when checking space before extraction.
  final int spaceMarginBytes;

  final List<ArchiveTask> _tasks = <ArchiveTask>[];
  int _nextId = 0;
  bool _disposed = false;
  int _concurrency;
  final Map<String, void Function()> _cancelByTask = {};
  final List<Future<void>> _activeRuns = [];

  /// Executions still in flight per task. A retried task must not start a new
  /// worker before the canceled one finished cleaning its staging, otherwise
  /// the old worker's late exception could clobber the new round.
  final Map<String, Future<void>> _activeByTask = {};

  /// How many extraction/compression tasks may run at the same time.
  int get concurrency => _concurrency;
  set concurrency(int value) {
    final next = value.clamp(1, maxConcurrency);
    if (next == _concurrency) return;
    _concurrency = next;
    _schedule();
  }

  /// Tasks in display order. Finished tasks stay until removed or cleared.
  List<ArchiveTask> get tasks => UnmodifiableListView(_tasks);

  /// Number of tasks that still need the user's attention or runner time.
  int get activeCount => _tasks.where((task) => task.isActive).length;

  bool get hasActive => _tasks.any((task) => task.isActive);

  ArchiveTask? get runningTask {
    for (final task in _tasks) {
      if (task.status == ArchiveTaskStatus.running) return task;
    }
    return null;
  }

  List<ArchiveTask> get runningTasks => _tasks
      .where((task) => task.status == ArchiveTaskStatus.running)
      .toList(growable: false);

  int get runningCount =>
      _tasks.where((task) => task.status == ArchiveTaskStatus.running).length;

  int get waitingCount =>
      _tasks.where((task) => task.status == ArchiveTaskStatus.queued).length;

  int get passwordCount => _tasks
      .where((task) => task.status == ArchiveTaskStatus.needsPassword)
      .length;

  ArchiveTask? task(String id) {
    for (final task in _tasks) {
      if (task.id == id) return task;
    }
    return null;
  }

  ArchiveTask addExtract(String archivePath, {String? password}) {
    final task = ArchiveTask(
      id: 'archive-${++_nextId}',
      kind: ArchiveTaskKind.extract,
      sourcePath: archivePath,
      parentDirectory: p.dirname(archivePath),
      password: password,
    );
    _tasks.add(task);
    _notify();
    _schedule();
    return task;
  }

  ArchiveTask addCompress(String sourcePath, ArchiveFormat format) {
    final task = ArchiveTask(
      id: 'archive-${++_nextId}',
      kind: ArchiveTaskKind.compress,
      sourcePath: sourcePath,
      parentDirectory: p.dirname(sourcePath),
      format: format,
    );
    _tasks.add(task);
    _notify();
    _schedule();
    return task;
  }

  /// Stops a queued, waiting-for-password or running task.
  void cancel(String id) {
    final task = this.task(id);
    if (task == null) return;
    switch (task.status) {
      case ArchiveTaskStatus.queued:
      case ArchiveTaskStatus.needsPassword:
        task.status = ArchiveTaskStatus.canceled;
        task.password = null;
      case ArchiveTaskStatus.running:
        task.status = ArchiveTaskStatus.canceled;
        task.password = null;
        _cancelByTask[task.id]?.call();
      case ArchiveTaskStatus.done:
      case ArchiveTaskStatus.failed:
      case ArchiveTaskStatus.canceled:
        return;
    }
    _notify();
  }

  /// Cancels everything that is not finished yet.
  void cancelAll() {
    for (final task in List<ArchiveTask>.of(_tasks)) {
      if (task.isActive) cancel(task.id);
    }
  }

  /// Puts a failed or canceled task back at the end of the queue. Preflight
  /// (space, source existence, output name) runs again when it starts.
  void retry(String id) {
    final task = this.task(id);
    if (task == null) return;
    if (task.status != ArchiveTaskStatus.failed &&
        task.status != ArchiveTaskStatus.canceled) {
      return;
    }
    task.status = ArchiveTaskStatus.queued;
    task.error = null;
    task.resultPath = null;
    task.skipped = 0;
    task.password = null;
    task.filesDone = 0;
    task.bytesDone = 0;
    task.currentName = '';
    _moveToEnd(task);
    _notify();
    _schedule();
  }

  /// Supplies a password for a task in `needsPassword` and queues it again at
  /// the end so it cannot jump ahead of tasks that were already waiting.
  void setPassword(String id, String password) {
    final task = this.task(id);
    if (task == null || task.status != ArchiveTaskStatus.needsPassword) return;
    task.password = password;
    task.error = null;
    task.status = ArchiveTaskStatus.queued;
    task.filesDone = 0;
    task.bytesDone = 0;
    task.currentName = '';
    _moveToEnd(task);
    _notify();
    _schedule();
  }

  /// Removes a task that is not currently running. Queued tasks are simply
  /// discarded; callers that need the "canceled" state should call [cancel].
  void remove(String id) {
    final task = this.task(id);
    if (task == null || task.status == ArchiveTaskStatus.running) return;
    if (task.status == ArchiveTaskStatus.queued) {
      task.status = ArchiveTaskStatus.canceled;
    }
    task.password = null;
    _tasks.remove(task);
    _notify();
  }

  void clearFinished() {
    _tasks.removeWhere(
      (task) =>
          task.status == ArchiveTaskStatus.done ||
          task.status == ArchiveTaskStatus.failed ||
          task.status == ArchiveTaskStatus.canceled,
    );
    _notify();
  }

  void _moveToEnd(ArchiveTask task) {
    if (_tasks.remove(task)) _tasks.add(task);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _schedule() {
    if (_disposed) return;
    // _execute marks the task running synchronously before its first await,
    // so counting running tasks here never starts more than the limit.
    while (runningCount < _concurrency) {
      ArchiveTask? next;
      for (final task in _tasks) {
        if (task.status == ArchiveTaskStatus.queued &&
            !_activeByTask.containsKey(task.id)) {
          next = task;
          break;
        }
      }
      if (next == null) break;
      final task = next;
      final future = _execute(task);
      _activeRuns.add(future);
      _activeByTask[task.id] = future;
      future.whenComplete(() {
        _activeRuns.remove(future);
        if (_activeByTask[task.id] == future) _activeByTask.remove(task.id);
        _schedule();
      });
    }
  }

  Future<void> _execute(ArchiveTask task) async {
    task.status = ArchiveTaskStatus.running;
    task.error = null;
    task.resultPath = null;
    task.skipped = 0;
    task.filesDone = 0;
    task.bytesDone = 0;
    task.currentName = '';
    _notify();

    void onProgress(ArchiveTaskProgress progress) {
      if (task.status != ArchiveTaskStatus.running) return;
      task.filesDone = progress.filesDone;
      task.filesTotal = progress.filesTotal;
      task.bytesDone = progress.bytesDone;
      task.bytesTotal = progress.bytesTotal;
      task.currentName = progress.currentName;
      _notify();
    }

    void onCancel(void Function() cancel) {
      _cancelByTask[task.id] = cancel;
      if (task.status == ArchiveTaskStatus.canceled) cancel();
    }

    try {
      final run = _run ?? _defaultRun;
      final outcome = await run(task, onProgress, onCancel);
      if (_disposed || task.status != ArchiveTaskStatus.running) return;
      task.status = ArchiveTaskStatus.done;
      task.resultPath = outcome.path;
      task.skipped = outcome.skipped;
      task.password = null;
    } on _ArchivePasswordRequired {
      // A stale completion must not overwrite a cancel or an immediate retry
      // that has already moved this task back to `queued`.
      if (_disposed || task.status != ArchiveTaskStatus.running) return;
      task.status = ArchiveTaskStatus.needsPassword;
      task.error = null;
      task.password = null;
    } on ArchivePasswordException catch (error) {
      if (_disposed || task.status != ArchiveTaskStatus.running) return;
      task.status = ArchiveTaskStatus.needsPassword;
      task.error = error.message;
      task.password = null;
    } on ArchiveExtractionCancelled {
      if (!_disposed && task.status == ArchiveTaskStatus.running) {
        task.status = ArchiveTaskStatus.canceled;
      }
      task.password = null;
    } on ArchiveCompressionCancelled {
      if (!_disposed && task.status == ArchiveTaskStatus.running) {
        task.status = ArchiveTaskStatus.canceled;
      }
      task.password = null;
    } catch (error) {
      if (_disposed || task.status != ArchiveTaskStatus.running) return;
      task.status = ArchiveTaskStatus.failed;
      task.error = _taskErrorText(error);
      task.password = null;
    } finally {
      _cancelByTask.remove(task.id);
      _notify();
    }
  }

  Future<ArchiveTaskOutcome> _defaultRun(
    ArchiveTask task,
    void Function(ArchiveTaskProgress progress) onProgress,
    void Function(void Function() cancel) onCancel,
  ) async {
    if (task.kind == ArchiveTaskKind.extract) {
      final preview = await inspectArchive(task.sourcePath);
      task.filesTotal = preview.fileCount;
      task.bytesTotal = preview.totalBytes;
      if (_disposed || task.status != ArchiveTaskStatus.running) {
        throw const ArchiveExtractionCancelled();
      }
      final password = task.password;
      if (preview.encrypted && (password == null || password.isEmpty)) {
        throw const _ArchivePasswordRequired();
      }
      final freeBytes = _freeBytes;
      final free = freeBytes == null
          ? -1
          : await freeBytes(task.parentDirectory);
      if (_disposed || task.status != ArchiveTaskStatus.running) {
        throw const ArchiveExtractionCancelled();
      }
      if (free >= 0 && free < preview.totalBytes + spaceMarginBytes) {
        throw AppException(
          '可用空间不足，需要约 ${formatArchiveBytes(preview.totalBytes)}',
        );
      }
      final extraction = ArchiveExtraction(
        request: ArchiveExtractionRequest(
          archivePath: task.sourcePath,
          parentDirectory: task.parentDirectory,
          folderName: archiveFolderNameFromPath(task.sourcePath),
          password: preview.encrypted ? password : null,
        ),
        onProgress: (progress) => onProgress(
          ArchiveTaskProgress(
            filesDone: progress.filesDone,
            filesTotal: progress.filesTotal,
            bytesDone: progress.bytesDone,
            bytesTotal: progress.bytesTotal,
            currentName: progress.currentName,
          ),
        ),
      );
      onCancel(extraction.cancel);
      final result = await extraction.start();
      return ArchiveTaskOutcome(
        path: result.directory,
        skipped: result.skipped,
      );
    }

    final format = task.format;
    if (format == null ||
        (format != ArchiveFormat.zip && format != ArchiveFormat.dzip)) {
      throw const AppException('暂不支持这个压缩格式');
    }
    final compression = ArchiveCompression(
      request: ArchiveCompressionRequest(
        sourcePath: task.sourcePath,
        parentDirectory: task.parentDirectory,
        targetName: archiveCompressionName(task.name, format),
        format: format,
      ),
      onProgress: (progress) => onProgress(
        ArchiveTaskProgress(
          filesDone: progress.filesDone,
          filesTotal: progress.filesTotal,
          bytesDone: progress.bytesDone,
          bytesTotal: progress.bytesTotal,
          currentName: progress.currentName,
        ),
      ),
    );
    onCancel(compression.cancel);
    final result = await compression.start();
    return ArchiveTaskOutcome(path: result.path, skipped: result.skipped);
  }

  /// Cancels the running worker and waits for it to remove its staging before
  /// returning. Used when the app closes; widget-level teardown uses [dispose].
  Future<void> close() async {
    if (_disposed) return;
    _disposed = true;
    for (final cancel in List.of(_cancelByTask.values)) {
      cancel();
    }
    _cancelByTask.clear();
    await Future.wait(List.of(_activeRuns));
    _tasks.clear();
    super.dispose();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final cancel in List.of(_cancelByTask.values)) {
      cancel();
    }
    _cancelByTask.clear();
    _tasks.clear();
    super.dispose();
  }
}

String _taskErrorText(Object error) => error is AppException
    ? error.message
    : error is FileSystemException
    ? '文件读写失败，请检查目录权限和可用空间'
    : '操作失败，请稍后重试';

String formatArchiveBytes(num bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble(), unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 ? 0 : 2)} ${units[unit]}';
}
