import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asterlink/archive/archive_errors.dart';
import 'package:asterlink/archive/archive_extractor.dart';
import 'package:asterlink/archive/archive_format.dart';
import 'package:asterlink/archive/archive_queue.dart';
import 'package:asterlink/core/json.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'archive_test_support.dart';

Future<void> _settle() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

Future<void> _waitForIdle(ArchiveQueue queue) async {
  for (var attempt = 0; attempt < 600; attempt++) {
    if (queue.waitingCount == 0 && queue.runningTask == null) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('queue did not become quiet');
}

void main() {
  test('runs queued tasks one at a time in FIFO order', () async {
    final started = <String>[];
    final gates = <Completer<ArchiveTaskOutcome>>[];
    final queue = ArchiveQueue(
      run: (task, progress, onCancel) {
        started.add(task.name);
        final gate = Completer<ArchiveTaskOutcome>();
        gates.add(gate);
        return gate.future;
      },
    );
    addTearDown(queue.dispose);

    final first = queue.addExtract('/tmp/a.zip');
    final second = queue.addCompress('/tmp/b', ArchiveFormat.zip);
    final third = queue.addExtract('/tmp/c.zip');
    await _settle();
    expect(started, ['a.zip']);
    expect(first.status, ArchiveTaskStatus.running);
    expect(second.status, ArchiveTaskStatus.queued);
    expect(third.status, ArchiveTaskStatus.queued);

    gates[0].complete(const ArchiveTaskOutcome(path: '/tmp/a'));
    await _settle();
    expect(started, ['a.zip', 'b']);
    expect(first.status, ArchiveTaskStatus.done);
    expect(second.status, ArchiveTaskStatus.running);

    gates[1].complete(const ArchiveTaskOutcome(path: '/tmp/b.zip'));
    await _settle();
    gates[2].complete(const ArchiveTaskOutcome(path: '/tmp/c'));
    await _waitForIdle(queue);
    expect(started, ['a.zip', 'b', 'c.zip']);
    expect(third.status, ArchiveTaskStatus.done);
    expect(queue.activeCount, 0);
  });

  test(
    'progress callbacks update the running task and notify listeners',
    () async {
      var notifications = 0;
      final gate = Completer<ArchiveTaskOutcome>();
      final queue = ArchiveQueue(
        run: (task, progress, onCancel) async {
          progress(
            const ArchiveTaskProgress(
              filesDone: 1,
              filesTotal: 4,
              bytesDone: 5,
              bytesTotal: 20,
              currentName: 'a.txt',
            ),
          );
          return gate.future;
        },
      );
      addTearDown(queue.dispose);
      queue.addListener(() => notifications++);
      final task = queue.addExtract('/tmp/a.zip');
      await _settle();
      expect(task.filesDone, 1);
      expect(task.filesTotal, 4);
      expect(task.bytesDone, 5);
      expect(task.bytesTotal, 20);
      expect(task.currentName, 'a.txt');
      expect(task.fraction, 0.25);
      expect(notifications, greaterThan(0));
      gate.complete(const ArchiveTaskOutcome(path: '/tmp/a'));
      await _waitForIdle(queue);
      expect(task.status, ArchiveTaskStatus.done);
    },
  );

  test('password-required tasks are skipped and rejoin at the tail', () async {
    final started = <String>[];
    final gates = <String, Completer<ArchiveTaskOutcome>>{};
    final queue = ArchiveQueue(
      run: (task, progress, onCancel) async {
        started.add(task.name);
        if (task.name == 'a.zip' && task.password != 'ok') {
          throw const ArchivePasswordException('密码不正确');
        }
        final gate = Completer<ArchiveTaskOutcome>();
        gates[task.name] = gate;
        return gate.future;
      },
    );
    addTearDown(queue.dispose);

    final a = queue.addExtract('/tmp/a.zip');
    final b = queue.addExtract('/tmp/b.zip');
    await _settle();
    expect(a.status, ArchiveTaskStatus.needsPassword);
    expect(started, ['a.zip', 'b.zip']);
    expect(b.status, ArchiveTaskStatus.running);
    expect(queue.passwordCount, 1);
    expect(queue.waitingCount, 0);

    queue.setPassword(a.id, 'ok');
    await _settle();
    // The running b stays first; a rejoins after it.
    expect(queue.tasks.map((task) => task.name), ['b.zip', 'a.zip']);
    expect(a.status, ArchiveTaskStatus.queued);
    expect(a.error, isNull);
    expect(a.password, 'ok');

    gates['b.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/b'));
    await _settle();
    expect(started, ['a.zip', 'b.zip', 'a.zip']);
    gates['a.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/a'));
    await _waitForIdle(queue);
    expect(a.status, ArchiveTaskStatus.done);
    expect(a.password, isNull);
  });

  test(
    'canceling a running task clears staging before the next one starts',
    () async {
      final started = <String>[];
      Completer<ArchiveTaskOutcome>? runningGate;
      final queue = ArchiveQueue(
        run: (task, progress, onCancel) {
          started.add(task.name);
          final gate = Completer<ArchiveTaskOutcome>();
          runningGate = gate;
          onCancel(() {
            gate.completeError(const ArchiveExtractionCancelled());
          });
          return gate.future;
        },
      );
      addTearDown(queue.dispose);

      final first = queue.addExtract('/tmp/a.zip');
      final second = queue.addExtract('/tmp/b.zip');
      await _settle();
      expect(started, ['a.zip']);
      queue.cancel(first.id);
      await _settle();
      expect(first.status, ArchiveTaskStatus.canceled);
      expect(started, ['a.zip', 'b.zip']);
      expect(second.status, ArchiveTaskStatus.running);
      runningGate!.complete(const ArchiveTaskOutcome(path: '/tmp/b'));
      await _waitForIdle(queue);
      expect(second.status, ArchiveTaskStatus.done);
    },
  );

  test(
    'retry while a canceled worker is still stopping is not clobbered',
    () async {
      final started = <String>[];
      Completer<ArchiveTaskOutcome>? gate;
      final queue = ArchiveQueue(
        run: (task, progress, onCancel) {
          started.add(task.name);
          final current = Completer<ArchiveTaskOutcome>();
          gate = current;
          onCancel(() {});
          return current.future;
        },
      );
      addTearDown(queue.dispose);

      final task = queue.addExtract('/tmp/a.zip');
      await _settle();
      expect(started, ['a.zip']);
      queue.cancel(task.id);
      expect(task.status, ArchiveTaskStatus.canceled);
      queue.retry(task.id);
      expect(task.status, ArchiveTaskStatus.queued);

      // The old worker now reports its delayed cancellation after cleanup.
      gate!.completeError(const ArchiveExtractionCancelled());
      await _settle();
      await _settle();
      expect(started, ['a.zip', 'a.zip']);
      expect(task.status, ArchiveTaskStatus.running);

      gate!.complete(const ArchiveTaskOutcome(path: '/tmp/a'));
      await _waitForIdle(queue);
      expect(task.status, ArchiveTaskStatus.done);
    },
  );

  test('canceling a queued task removes it without running it', () async {
    final started = <String>[];
    final gate = Completer<ArchiveTaskOutcome>();
    final queue = ArchiveQueue(
      run: (task, progress, onCancel) {
        started.add(task.name);
        return gate.future;
      },
    );
    addTearDown(queue.dispose);

    queue.addExtract('/tmp/a.zip');
    final b = queue.addExtract('/tmp/b.zip');
    await _settle();
    queue.cancel(b.id);
    await _settle();
    expect(b.status, ArchiveTaskStatus.canceled);
    gate.complete(const ArchiveTaskOutcome(path: '/tmp/a'));
    await _waitForIdle(queue);
    expect(started, ['a.zip']);
  });

  test(
    'a failure does not stop the queue; retry rejoins at the tail',
    () async {
      final started = <String>[];
      var failuresLeft = 1;
      final queue = ArchiveQueue(
        run: (task, progress, onCancel) async {
          started.add(task.name);
          if (task.name == 'a.zip' && failuresLeft > 0) {
            failuresLeft--;
            throw const AppException('磁盘写满了');
          }
          return ArchiveTaskOutcome(path: '/tmp/${task.name}');
        },
      );
      addTearDown(queue.dispose);

      final a = queue.addExtract('/tmp/a.zip');
      final b = queue.addExtract('/tmp/b.zip');
      await _waitForIdle(queue);
      expect(a.status, ArchiveTaskStatus.failed);
      expect(a.error, '磁盘写满了');
      expect(b.status, ArchiveTaskStatus.done);
      expect(started, ['a.zip', 'b.zip']);

      queue.retry(a.id);
      await _waitForIdle(queue);
      expect(a.status, ArchiveTaskStatus.done);
      expect(started, ['a.zip', 'b.zip', 'a.zip']);
      expect(queue.tasks.last.name, 'a.zip');
    },
  );

  test('clearFinished keeps active and password-waiting tasks', () async {
    final gate = Completer<ArchiveTaskOutcome>();
    final queue = ArchiveQueue(
      run: (task, progress, onCancel) {
        if (task.name == 'wait.zip') {
          throw const ArchivePasswordException('密码不正确');
        }
        return gate.future;
      },
    );
    addTearDown(queue.dispose);

    final wait = queue.addExtract('/tmp/wait.zip');
    final done = queue.addExtract('/tmp/done.zip');
    await _settle();
    expect(wait.status, ArchiveTaskStatus.needsPassword);
    expect(done.status, ArchiveTaskStatus.running);
    gate.complete(const ArchiveTaskOutcome(path: '/tmp/done'));
    await _waitForIdle(queue);
    expect(done.status, ArchiveTaskStatus.done);

    queue.clearFinished();
    expect(queue.tasks, [wait]);
    queue.cancelAll();
    expect(wait.status, ArchiveTaskStatus.canceled);
    queue.clearFinished();
    expect(queue.tasks, isEmpty);
  });

  test('extracts queued archives with collision-safe folder names', () async {
    final temp = await Directory.systemTemp.createTemp('asterlink-queue-');
    addTearDown(() => temp.delete(recursive: true));
    await File(p.join(temp.path, 'a.zip')).writeAsBytes(
      testZipBytes([('a.txt', utf8.encode('alpha'))]),
      flush: true,
    );
    await File(
      p.join(temp.path, 'b.zip'),
    ).writeAsBytes(testZipBytes([('b.txt', utf8.encode('beta'))]), flush: true);

    final queue = ArchiveQueue(freeBytes: (path) async => 1 << 40);
    addTearDown(queue.close);
    final first = queue.addExtract(p.join(temp.path, 'a.zip'));
    final second = queue.addExtract(p.join(temp.path, 'a.zip'));
    final third = queue.addExtract(p.join(temp.path, 'b.zip'));
    await _waitForIdle(queue);

    expect(first.status, ArchiveTaskStatus.done);
    expect(second.status, ArchiveTaskStatus.done);
    expect(third.status, ArchiveTaskStatus.done);
    expect(p.basename(first.resultPath!), 'a');
    expect(p.basename(second.resultPath!), 'a (2)');
    expect(p.basename(third.resultPath!), 'b');
    expect(
      await File(p.join(first.resultPath!, 'a.txt')).readAsString(),
      'alpha',
    );
    expect(
      await File(p.join(third.resultPath!, 'b.txt')).readAsString(),
      'beta',
    );
  });

  test('queued compression produces one archive per task', () async {
    final temp = await Directory.systemTemp.createTemp('asterlink-queue-zip-');
    addTearDown(() => temp.delete(recursive: true));
    await File(p.join(temp.path, 'one.txt')).writeAsString('one');
    await File(p.join(temp.path, 'two.txt')).writeAsString('two');

    final queue = ArchiveQueue(freeBytes: (path) async => 1 << 40);
    addTearDown(queue.close);
    queue.addCompress(p.join(temp.path, 'one.txt'), ArchiveFormat.zip);
    queue.addCompress(p.join(temp.path, 'two.txt'), ArchiveFormat.dzip);
    await _waitForIdle(queue);

    expect(
      queue.tasks.every((task) => task.status == ArchiveTaskStatus.done),
      isTrue,
    );
    expect(File(p.join(temp.path, 'one.txt.zip')).existsSync(), isTrue);
    expect(File(p.join(temp.path, 'two.txt.dzip')).existsSync(), isTrue);
  });

  test(
    'a real encrypted archive reports needsPassword then accepts the password',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'asterlink-queue-secret-',
      );
      addTearDown(() => temp.delete(recursive: true));
      await File(p.join(temp.path, 'secret.zip')).writeAsBytes(
        testZipBytes([('a.txt', utf8.encode('alpha'))], password: 'secret'),
        flush: true,
      );

      final queue = ArchiveQueue(freeBytes: (path) async => 1 << 40);
      addTearDown(queue.close);
      final task = queue.addExtract(p.join(temp.path, 'secret.zip'));
      await _waitForIdle(queue);
      expect(task.status, ArchiveTaskStatus.needsPassword);
      expect(task.error, isNull);

      queue.setPassword(task.id, 'wrong');
      await _waitForIdle(queue);
      expect(task.status, ArchiveTaskStatus.needsPassword);
      expect(task.error, '密码不正确');

      queue.setPassword(task.id, 'secret');
      await _waitForIdle(queue);
      expect(task.status, ArchiveTaskStatus.done);
      expect(
        await File(p.join(task.resultPath!, 'a.txt')).readAsString(),
        'alpha',
      );
    },
  );

  test(
    'concurrency runs several tasks at once and keeps FIFO start order',
    () async {
      final started = <String>[];
      final gates = <String, Completer<ArchiveTaskOutcome>>{};
      final queue = ArchiveQueue(
        concurrency: 2,
        run: (task, progress, onCancel) {
          started.add(task.name);
          final gate = Completer<ArchiveTaskOutcome>();
          gates[task.name] = gate;
          return gate.future;
        },
      );
      addTearDown(queue.dispose);

      final a = queue.addExtract('/tmp/a.zip');
      final b = queue.addCompress('/tmp/b', ArchiveFormat.zip);
      final c = queue.addExtract('/tmp/c.zip');
      await _settle();
      expect(started, ['a.zip', 'b']);
      expect(a.status, ArchiveTaskStatus.running);
      expect(b.status, ArchiveTaskStatus.running);
      expect(c.status, ArchiveTaskStatus.queued);
      expect(queue.runningCount, 2);

      gates['a.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/a'));
      await _settle();
      expect(started, ['a.zip', 'b', 'c.zip']);
      expect(c.status, ArchiveTaskStatus.running);
      expect(b.status, ArchiveTaskStatus.running);

      gates['b']!.complete(const ArchiveTaskOutcome(path: '/tmp/b.zip'));
      gates['c.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/c'));
      await _waitForIdle(queue);
      expect(queue.activeCount, 0);
    },
  );

  test(
    'canceling one running task does not stop its parallel sibling',
    () async {
      final started = <String>[];
      final gates = <String, Completer<ArchiveTaskOutcome>>{};
      final canceled = <String>[];
      final queue = ArchiveQueue(
        concurrency: 2,
        run: (task, progress, onCancel) {
          started.add(task.name);
          final gate = Completer<ArchiveTaskOutcome>();
          gates[task.name] = gate;
          onCancel(() {
            canceled.add(task.name);
            gate.completeError(const ArchiveExtractionCancelled());
          });
          return gate.future;
        },
      );
      addTearDown(queue.dispose);

      final a = queue.addExtract('/tmp/a.zip');
      final b = queue.addExtract('/tmp/b.zip');
      final c = queue.addExtract('/tmp/c.zip');
      await _settle();
      expect(started, ['a.zip', 'b.zip']);

      queue.cancel(a.id);
      await _settle();
      expect(canceled, ['a.zip']);
      expect(a.status, ArchiveTaskStatus.canceled);
      expect(b.status, ArchiveTaskStatus.running);
      // The freed slot picks up the next queued task.
      expect(started, ['a.zip', 'b.zip', 'c.zip']);
      expect(c.status, ArchiveTaskStatus.running);

      gates['b.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/b'));
      gates['c.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/c'));
      await _waitForIdle(queue);
      expect(b.status, ArchiveTaskStatus.done);
      expect(c.status, ArchiveTaskStatus.done);
    },
  );

  test(
    'raising concurrency starts waiting tasks; lowering lets runners finish',
    () async {
      final started = <String>[];
      final gates = <String, Completer<ArchiveTaskOutcome>>{};
      final queue = ArchiveQueue(
        run: (task, progress, onCancel) {
          started.add(task.name);
          final gate = Completer<ArchiveTaskOutcome>();
          gates[task.name] = gate;
          return gate.future;
        },
      );
      addTearDown(queue.dispose);

      final a = queue.addExtract('/tmp/a.zip');
      final b = queue.addExtract('/tmp/b.zip');
      final c = queue.addExtract('/tmp/c.zip');
      await _settle();
      expect(started, ['a.zip']);

      queue.concurrency = 3;
      await _settle();
      expect(started, ['a.zip', 'b.zip', 'c.zip']);

      // Lowering the limit does not cancel or pause running workers.
      queue.concurrency = 1;
      await _settle();
      expect(a.status, ArchiveTaskStatus.running);
      expect(b.status, ArchiveTaskStatus.running);
      expect(c.status, ArchiveTaskStatus.running);

      gates['a.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/a'));
      await _settle();
      // No new task starts while three are still running above the limit.
      expect(queue.runningCount, 2);
      gates['b.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/b'));
      gates['c.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/c'));
      await _waitForIdle(queue);
      expect(queue.activeCount, 0);
      expect(queue.concurrency, 1);
    },
  );

  test('close cancels every parallel worker', () async {
    final canceled = <String>[];
    final gates = <String, Completer<ArchiveTaskOutcome>>{};
    final queue = ArchiveQueue(
      concurrency: 2,
      run: (task, progress, onCancel) {
        final gate = Completer<ArchiveTaskOutcome>();
        gates[task.name] = gate;
        onCancel(() {
          canceled.add(task.name);
          gate.completeError(const ArchiveExtractionCancelled());
        });
        return gate.future;
      },
    );
    queue.addExtract('/tmp/a.zip');
    queue.addExtract('/tmp/b.zip');
    queue.addExtract('/tmp/c.zip');
    await _settle();
    expect(gates.keys, containsAll(['a.zip', 'b.zip']));

    await queue.close();
    expect(canceled, containsAll(['a.zip', 'b.zip']));
    expect(queue.tasks, isEmpty);
  });
}
