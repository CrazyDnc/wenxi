import 'dart:convert';
import 'dart:io';

import 'package:asterlink/archive/archive_queue.dart';
import 'package:asterlink/ui/archive_extract_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'archive_test_support.dart';

Future<void> _waitForBusy(
  WidgetTester tester,
  ArchiveQueue queue,
  bool Function() ready, {
  int attempts = 200,
}) async {
  for (var attempt = 0; attempt < attempts; attempt++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  fail('Timed out waiting for the dialog or queue');
}

Future<void> _openDialog(
  WidgetTester tester,
  ArchiveExtractDialog dialog,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            key: const Key('open-archive-dialog'),
            onPressed: () => showDialog<bool>(
              context: context,
              barrierDismissible: false,
              builder: (_) => dialog,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open-archive-dialog')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('dialog lists a dzip, queues it and the queue extracts it', (
    tester,
  ) async {
    final temp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('asterlink-archive-dialog-'),
    ))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => temp.delete(recursive: true));
    });
    final archivePath = p.join(temp.path, 'photos.dzip');
    await tester.runAsync(() async {
      await File(archivePath).writeAsBytes(
        testDzipBytes([
          ('a.txt', utf8.encode('alpha')),
          ('nested/b.txt', utf8.encode('beta')),
        ]),
        flush: true,
      );
    });
    final queue = ArchiveQueue(freeBytes: (path) async => 1 << 40);
    addTearDown(queue.dispose);

    await _openDialog(
      tester,
      ArchiveExtractDialog(
        archivePath: archivePath,
        parentDirectory: temp.path,
        folderName: 'photos',
        queue: queue,
      ),
    );
    await _waitForBusy(
      tester,
      queue,
      () => find.text('开始解压').evaluate().isNotEmpty,
    );

    expect(find.textContaining('DZIP'), findsOneWidget);
    expect(find.textContaining('2 个文件'), findsOneWidget);
    expect(find.text('开始解压'), findsOneWidget);

    await tester.tap(find.text('开始解压'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(queue.tasks, hasLength(1));
    expect(find.text('开始解压'), findsNothing);
    await _waitForBusy(
      tester,
      queue,
      () => queue.tasks.single.status == ArchiveTaskStatus.done,
    );
    expect(
      await tester.runAsync(
        () => File(p.join(temp.path, 'photos', 'a.txt')).readAsString(),
      ),
      'alpha',
    );
    expect(
      await tester.runAsync(
        () =>
            File(p.join(temp.path, 'photos', 'nested', 'b.txt')).readAsString(),
      ),
      'beta',
    );
  });

  testWidgets('encrypted archive password can be revealed and hidden again', (
    tester,
  ) async {
    final temp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('asterlink-archive-secret-'),
    ))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => temp.delete(recursive: true));
    });
    final archivePath = p.join(temp.path, 'locked.dzip');
    await tester.runAsync(() async {
      await File(archivePath).writeAsBytes(
        testDzipBytes([
          ('a.txt', utf8.encode('alpha')),
        ], password: 'secret'),
        flush: true,
      );
    });
    final queue = ArchiveQueue(freeBytes: (path) async => 1 << 40);
    addTearDown(queue.dispose);
    await _openDialog(
      tester,
      ArchiveExtractDialog(
        archivePath: archivePath,
        parentDirectory: temp.path,
        folderName: 'locked',
        queue: queue,
      ),
    );
    await _waitForBusy(
      tester,
      queue,
      () => find.byKey(const Key('archive-password')).evaluate().isNotEmpty,
    );
    TextField field() =>
        tester.widget<TextField>(find.byKey(const Key('archive-password')));
    expect(field().obscureText, isTrue);
    await tester.tap(find.byKey(const Key('archive-password-toggle')));
    await tester.pump();
    expect(field().obscureText, isFalse);
    await tester.tap(find.byKey(const Key('archive-password-toggle')));
    await tester.pump();
    expect(field().obscureText, isTrue);
    // Revealing the password does not change what gets submitted.
    await tester.tap(find.byKey(const Key('archive-password-toggle')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('archive-password')),
      'secret',
    );
    await tester.tap(find.text('开始解压'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await _waitForBusy(
      tester,
      queue,
      () => queue.tasks.single.status == ArchiveTaskStatus.done,
    );
    expect(
      await tester.runAsync(
        () => File(p.join(temp.path, 'locked', 'a.txt')).readAsString(),
      ),
      'alpha',
    );
  });

  testWidgets('dialog explains an unsupported archive instead of extracting', (
    tester,
  ) async {
    final temp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('asterlink-archive-bad-'),
    ))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => temp.delete(recursive: true));
    });
    final archivePath = p.join(temp.path, 'note.zip');
    await tester.runAsync(
      () => File(archivePath).writeAsString('not an archive'),
    );
    final queue = ArchiveQueue();
    addTearDown(queue.dispose);
    await _openDialog(
      tester,
      ArchiveExtractDialog(
        archivePath: archivePath,
        parentDirectory: temp.path,
        folderName: 'note',
        queue: queue,
      ),
    );
    await _waitForBusy(
      tester,
      queue,
      () => find.text('关闭').evaluate().isNotEmpty,
    );
    expect(find.text('不是支持的压缩包格式'), findsOneWidget);
    expect(find.text('开始解压'), findsNothing);
    expect(queue.tasks, isEmpty);
  });
}
