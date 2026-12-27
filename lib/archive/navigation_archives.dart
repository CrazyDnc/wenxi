import 'package:flutter/foundation.dart';

import '../download/navigation_transfers.dart';
import 'archive_queue.dart';

@immutable
class NavigationArchiveStatus extends NavigationActivityStatus {
  const NavigationArchiveStatus({
    this.extracting = 0,
    this.compressing = 0,
    this.waiting = 0,
    this.passwords = 0,
    this.progress = -1,
    this.completion = 0,
  });

  final int extracting, compressing, waiting, passwords;
  @override
  final int progress, completion;

  @override
  int get active => extracting + compressing + waiting + passwords;

  @override
  String get description {
    if (active == 0) return '';
    final parts = [
      if (extracting > 0) '$extracting 个解压',
      if (compressing > 0) '$compressing 个压缩',
    ];
    final running = parts.isEmpty ? '归档任务' : parts.join('，');
    return '$running正在处理'
        '${progress < 0 ? '' : '，本批进度 $progress%'}'
        '${waiting > 0 ? '，等待 $waiting 个' : ''}'
        '${passwords > 0 ? '，需要密码 $passwords 个' : ''}';
  }

  @override
  bool operator ==(Object other) =>
      other is NavigationArchiveStatus &&
      (extracting, compressing, waiting, passwords, progress, completion) ==
          (
            other.extracting,
            other.compressing,
            other.waiting,
            other.passwords,
            other.progress,
            other.completion,
          );

  @override
  int get hashCode => Object.hash(
    extracting,
    compressing,
    waiting,
    passwords,
    progress,
    completion,
  );
}

/// Observes the archive queue for the「文件」navigation badge. Mirrors
/// [NavigationTransfers]: only the current batch produces progress and the
/// completion pulse; removed history never triggers feedback.
class NavigationArchives extends ValueNotifier<NavigationArchiveStatus> {
  NavigationArchives(this.queue) : super(const NavigationArchiveStatus()) {
    queue.addListener(_sync);
    _sync();
  }

  final ArchiveQueue queue;
  Set<String> _previous = {};
  int _finishedBytes = 0;
  int _batchDone = 0;
  bool _batchInterrupted = false;

  void _sync() {
    var extracting = 0, compressing = 0, waiting = 0, passwords = 0;
    var bytes = 0, total = 0;
    var known = true;
    final current = <String>{};
    for (final task in queue.tasks) {
      if (!task.isActive) continue;
      current.add(task.id);
      switch (task.status) {
        case ArchiveTaskStatus.running:
          if (task.kind == ArchiveTaskKind.extract) {
            extracting++;
          } else {
            compressing++;
          }
          if (task.bytesTotal <= 0) {
            known = false;
          } else {
            total += task.bytesTotal;
            bytes += task.bytesDone.clamp(0, task.bytesTotal);
          }
        case ArchiveTaskStatus.queued:
          waiting++;
        case ArchiveTaskStatus.needsPassword:
          passwords++;
        case ArchiveTaskStatus.done:
        case ArchiveTaskStatus.failed:
        case ArchiveTaskStatus.canceled:
          break;
      }
    }
    for (final id in _previous) {
      if (current.contains(id)) continue;
      final task = queue.task(id);
      if (task == null) continue;
      if (task.status == ArchiveTaskStatus.done) {
        _batchDone++;
        _finishedBytes += task.bytesTotal.clamp(0, 1 << 62);
      } else {
        _batchInterrupted = true;
      }
    }
    var completion = value.completion;
    if (current.isEmpty) {
      if (_previous.isNotEmpty && _batchDone > 0 && !_batchInterrupted) {
        completion++;
      }
      _finishedBytes = 0;
      _batchDone = 0;
      _batchInterrupted = false;
    }
    _previous = current;
    final denominator = total + _finishedBytes;
    value = NavigationArchiveStatus(
      extracting: extracting,
      compressing: compressing,
      waiting: waiting,
      passwords: passwords,
      progress: current.isNotEmpty && known && denominator > 0
          ? ((bytes + _finishedBytes) * 100 ~/ denominator).clamp(0, 99)
          : -1,
      completion: completion,
    );
  }

  @override
  void dispose() {
    queue.removeListener(_sync);
    super.dispose();
  }
}
