import 'dart:convert';
import 'dart:io';

import 'package:asterlink/archive/archive_format.dart';
import 'package:asterlink/archive/archive_queue.dart';
import 'package:asterlink/ui/app_popup_menu.dart';
import 'package:asterlink/ui/local_files_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'archive_test_support.dart';
import 'browser_test_support.dart';

Future<void> _waitFor(
  WidgetTester tester,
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
  fail('Timed out waiting for the expected widget, file or queue state');
}

Future<Directory> _savedDirectory(BrowserUiFixture fixture) async {
  final saved = Directory(p.join(fixture.directory.path, 'saved'));
  await saved.create(recursive: true);
  return saved;
}

Future<void> _pumpPage(
  WidgetTester tester,
  BrowserUiFixture fixture, {
  String waitFor = 'a.txt',
}) async {
  await tester.pumpWidget(
    MaterialApp(home: Scaffold(body: LocalFilesPage(fixture.services))),
  );
  await _waitFor(tester, () => find.text(waitFor).evaluate().isNotEmpty);
}

void main() {
  testWidgets('selection bar keeps six actions in one row at phone width', (
    tester,
  ) async {
    final fixture = await BrowserUiFixture.create();
    try {
      final saved = await tester.runAsync(() => _savedDirectory(fixture));
      final directory = saved!;
      await tester.runAsync(() async {
        await File(p.join(directory.path, 'a.txt')).writeAsString('a');
        await File(p.join(directory.path, 'pack.zip')).writeAsBytes(
          testZipBytes([('x.txt', utf8.encode('x'))]),
          flush: true,
        );
      });
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pumpPage(tester, fixture);

      await tester.longPress(find.byKey(const ValueKey('local-file-a.txt')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-file-pack.zip')));
      await tester.pumpAndSettle();

      const keys = [
        'local-files-move-selected',
        'local-files-copy-selected',
        'local-files-rename-selected',
        'local-files-compress-selected',
        'local-files-extract-selected',
        'local-files-delete-selected',
      ];
      for (final key in keys) {
        expect(find.byKey(Key(key)), findsOneWidget);
      }
      final centers = [
        for (final key in keys) tester.getCenter(find.byKey(Key(key))),
      ];
      for (final center in centers) {
        expect(center.dy, moreOrLessEquals(centers.first.dy, epsilon: .1));
        expect(center.dx, greaterThanOrEqualTo(0));
        expect(center.dx, lessThanOrEqualTo(320));
      }
      expect(tester.takeException(), isNull);

      TextButton buttonFor(String key) => tester.widget<TextButton>(
        find.descendant(
          of: find.byKey(Key(key)),
          matching: find.byType(TextButton),
        ),
      );

      // Both selected entries include an archive, so extraction is enabled.
      expect(buttonFor('local-files-extract-selected').onPressed, isNotNull);
      expect(buttonFor('local-files-compress-selected').onPressed, isNotNull);

      // Deselecting the archive leaves the same one-row layout and disables 解压.
      await tester.tap(find.byKey(const ValueKey('local-file-pack.zip')));
      await tester.pumpAndSettle();
      expect(buttonFor('local-files-extract-selected').onPressed, isNull);
      expect(buttonFor('local-files-compress-selected').onPressed, isNotNull);
      final centersAfter = [
        for (final key in keys) tester.getCenter(find.byKey(Key(key))),
      ];
      for (final center in centersAfter) {
        expect(center.dy, moreOrLessEquals(centersAfter.first.dy, epsilon: .1));
      }
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets('batch compress enqueues one task per selected entry', (
    tester,
  ) async {
    final fixture = await BrowserUiFixture.create();
    try {
      final saved = await tester.runAsync(() => _savedDirectory(fixture));
      final directory = saved!;
      await tester.runAsync(() async {
        await File(p.join(directory.path, 'a.txt')).writeAsString('a');
        await File(p.join(directory.path, 'b.txt')).writeAsString('b');
      });
      await _pumpPage(tester, fixture);

      await tester.longPress(find.byKey(const ValueKey('local-file-a.txt')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-file-b.txt')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('local-files-compress-selected')));
      await tester.pumpAndSettle();
      expect(find.text('压缩格式'), findsOneWidget);
      await tester.tap(find.byKey(const Key('local-files-compress-confirm')));
      await tester.pump();

      final queue = fixture.services.archives;
      expect(queue.tasks, hasLength(2));
      expect(
        queue.tasks.every(
          (task) =>
              task.kind == ArchiveTaskKind.compress &&
              task.format == ArchiveFormat.zip,
        ),
        isTrue,
      );
      expect(find.text('已选 2 项'), findsNothing);

      await _waitFor(
        tester,
        () =>
            queue.tasks.every((task) => task.status == ArchiveTaskStatus.done),
      );
      await tester.pump();
      expect(
        await tester.runAsync(
          () => File(p.join(directory.path, 'a.txt.zip')).exists(),
        ),
        isTrue,
      );
      expect(
        await tester.runAsync(
          () => File(p.join(directory.path, 'b.txt.zip')).exists(),
        ),
        isTrue,
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets('batch extract queues archives and skips non-archives', (
    tester,
  ) async {
    final fixture = await BrowserUiFixture.create();
    try {
      final saved = await tester.runAsync(() => _savedDirectory(fixture));
      final directory = saved!;
      await tester.runAsync(() async {
        await File(p.join(directory.path, 'a.zip')).writeAsBytes(
          testZipBytes([('a.txt', utf8.encode('alpha'))]),
          flush: true,
        );
        await File(p.join(directory.path, 'b.zip')).writeAsBytes(
          testZipBytes([('b.txt', utf8.encode('beta'))]),
          flush: true,
        );
        await File(p.join(directory.path, 'c.txt')).writeAsString('c');
      });
      await _pumpPage(tester, fixture, waitFor: 'c.txt');

      for (final name in ['a.zip', 'b.zip', 'c.txt']) {
        if (name == 'a.zip') {
          await tester.longPress(find.byKey(ValueKey('local-file-$name')));
        } else {
          await tester.tap(find.byKey(ValueKey('local-file-$name')));
        }
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('local-files-extract-selected')));
      final queue = fixture.services.archives;
      // Batch extraction preflights archive headers before enqueueing.
      await _waitFor(tester, () => queue.tasks.length == 2);
      await tester.pump();
      expect(queue.tasks, hasLength(2));
      expect(
        queue.tasks.every((task) => task.kind == ArchiveTaskKind.extract),
        isTrue,
      );
      expect(find.text('已选 3 项'), findsNothing);

      await _waitFor(
        tester,
        () =>
            queue.tasks.every((task) => task.status == ArchiveTaskStatus.done),
      );
      await tester.pump();
      expect(
        await tester.runAsync(
          () => File(p.join(directory.path, 'a', 'a.txt')).readAsString(),
        ),
        'alpha',
      );
      expect(
        await tester.runAsync(
          () => File(p.join(directory.path, 'b', 'b.txt')).readAsString(),
        ),
        'beta',
      );
      // The queue strip disappears once every task is settled.
      expect(
        find.byKey(const Key('local-files-archive-progress')),
        findsNothing,
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets(
    'row actions expose copy, compress and extract while the overflow stays compact',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      try {
        final saved = await tester.runAsync(() => _savedDirectory(fixture));
        final directory = saved!;
        await tester.runAsync(() async {
          await File(p.join(directory.path, 'a.txt')).writeAsString('a');
          await File(p.join(directory.path, 'pack.zip')).writeAsBytes(
            testZipBytes([('x.txt', utf8.encode('x'))]),
            flush: true,
          );
        });
        await _pumpPage(tester, fixture);

        expect(
          find.byKey(const ValueKey('local-file-action-a.txt-copy')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('local-file-action-a.txt-extract')),
          findsNothing,
        );
        final menu = tester.widget<AppPopupMenuButton<String>>(
          find.byKey(const ValueKey('local-file-menu-a.txt')),
        );
        expect(menu.compact, isTrue);
        expect(menu.menuConstraints!.maxWidth, 224);
        expect(menu.actions.map((action) => action.value), ['share']);

        await tester.tap(
          find.byKey(const ValueKey('local-file-action-a.txt-copy')),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await _waitFor(tester, () => find.text('复制到').evaluate().isNotEmpty);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('local-file-action-pack.zip-extract')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('local-file-action-pack.zip-compress')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('local-file-action-pack.zip-copy')),
          findsOneWidget,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );

  testWidgets(
    'queue strip appears while busy and the task sheet clears history',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      try {
        final saved = await tester.runAsync(() => _savedDirectory(fixture));
        final directory = saved!;
        await tester.runAsync(() async {
          await File(p.join(directory.path, 'a.zip')).writeAsBytes(
            testZipBytes([('a.txt', utf8.encode('alpha'))]),
            flush: true,
          );
        });
        await _pumpPage(tester, fixture, waitFor: 'a.zip');

        final queued = fixture.services.archives.addExtract(
          p.join(directory.path, 'a.zip'),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('local-files-archive-progress')),
          findsOneWidget,
        );
        expect(find.textContaining('正在解压'), findsOneWidget);

        await _waitFor(tester, () => queued.status == ArchiveTaskStatus.done);
        await tester.pump();
        expect(
          find.byKey(const Key('local-files-archive-progress')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('local-files-archive-tasks')));
        await tester.pumpAndSettle();
        expect(find.text('归档任务'), findsOneWidget);
        expect(find.textContaining('已解压到'), findsWidgets);
        await tester.tap(
          find.byKey(const Key('local-files-archive-clear-finished')),
        );
        await tester.pumpAndSettle();
        expect(fixture.services.archives.tasks, isEmpty);
        expect(find.text('没有归档任务'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );

  testWidgets('batch extract asks one password for all encrypted archives', (
    tester,
  ) async {
    final fixture = await BrowserUiFixture.create();
    try {
      final saved = await tester.runAsync(() => _savedDirectory(fixture));
      final directory = saved!;
      await tester.runAsync(() async {
        await File(p.join(directory.path, 'a.zip')).writeAsBytes(
          testZipBytes([('a.txt', utf8.encode('alpha'))], password: 'secret'),
          flush: true,
        );
        await File(p.join(directory.path, 'b.zip')).writeAsBytes(
          testZipBytes([('b.txt', utf8.encode('beta'))], password: 'secret'),
          flush: true,
        );
      });
      await _pumpPage(tester, fixture, waitFor: 'b.zip');

      await tester.longPress(find.byKey(const ValueKey('local-file-a.zip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-file-b.zip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('local-files-extract-selected')));

      // Preflight reads the archive headers, then a single password dialog
      // covers every encrypted archive in the batch.
      await _waitFor(
        tester,
        () => find
            .byKey(const Key('local-files-archive-password'))
            .evaluate()
            .isNotEmpty,
      );
      expect(find.text('批量解压'), findsOneWidget);
      expect(find.textContaining('2 个已加密'), findsOneWidget);
      // The shared password field starts masked; the eye toggle reveals it.
      TextField passwordField() => tester.widget<TextField>(
        find.byKey(const Key('local-files-archive-password')),
      );
      expect(passwordField().obscureText, isTrue);
      await tester.tap(
        find.byKey(const Key('local-files-archive-password-toggle')),
      );
      await tester.pump();
      expect(passwordField().obscureText, isFalse);
      await tester.tap(
        find.byKey(const Key('local-files-archive-password-toggle')),
      );
      await tester.pump();
      expect(passwordField().obscureText, isTrue);
      await tester.enterText(
        find.byKey(const Key('local-files-archive-password')),
        'secret',
      );
      await tester.tap(
        find.byKey(const Key('local-files-archive-password-submit')),
      );

      final queue = fixture.services.archives;
      await _waitFor(tester, () => queue.tasks.length == 2);
      await _waitFor(
        tester,
        () =>
            queue.tasks.every((task) => task.status == ArchiveTaskStatus.done),
      );
      await tester.pump();
      expect(
        await tester.runAsync(
          () => File(p.join(directory.path, 'a', 'a.txt')).readAsString(),
        ),
        'alpha',
      );
      expect(
        await tester.runAsync(
          () => File(p.join(directory.path, 'b', 'b.txt')).readAsString(),
        ),
        'beta',
      );
      // No per-task password prompts after the shared batch password.
      expect(
        find.byKey(const Key('local-files-archive-password')),
        findsNothing,
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets('a wrong batch password is retried once for all waiting tasks', (
    tester,
  ) async {
    final fixture = await BrowserUiFixture.create();
    try {
      final saved = await tester.runAsync(() => _savedDirectory(fixture));
      final directory = saved!;
      await tester.runAsync(() async {
        await File(p.join(directory.path, 'a.zip')).writeAsBytes(
          testZipBytes([('a.txt', utf8.encode('alpha'))], password: 'secret'),
          flush: true,
        );
        await File(p.join(directory.path, 'b.zip')).writeAsBytes(
          testZipBytes([('b.txt', utf8.encode('beta'))], password: 'secret'),
          flush: true,
        );
      });
      await _pumpPage(tester, fixture, waitFor: 'b.zip');

      await tester.longPress(find.byKey(const ValueKey('local-file-a.zip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-file-b.zip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('local-files-extract-selected')));
      await _waitFor(
        tester,
        () => find
            .byKey(const Key('local-files-archive-password'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.enterText(
        find.byKey(const Key('local-files-archive-password')),
        'wrong',
      );
      await tester.tap(
        find.byKey(const Key('local-files-archive-password-submit')),
      );

      final queue = fixture.services.archives;
      await _waitFor(
        tester,
        () => queue.tasks.length == 2 && queue.passwordCount == 2,
      );
      // The auto prompt offers to reuse the retry password for every task
      // that is waiting, even if it opened before the second worker failed.
      await _waitFor(
        tester,
        () => find
            .byKey(const Key('local-files-archive-password-apply-all'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.enterText(
        find.byKey(const Key('local-files-archive-password')),
        'secret',
      );
      await tester.tap(
        find.byKey(const Key('local-files-archive-password-submit')),
      );
      await _waitFor(
        tester,
        () =>
            queue.tasks.every((task) => task.status == ArchiveTaskStatus.done),
      );
      await tester.pump();
      expect(
        await tester.runAsync(
          () => File(p.join(directory.path, 'a', 'a.txt')).readAsString(),
        ),
        'alpha',
      );
      expect(
        await tester.runAsync(
          () => File(p.join(directory.path, 'b', 'b.txt')).readAsString(),
        ),
        'beta',
      );
      expect(
        find.byKey(const Key('local-files-archive-password')),
        findsNothing,
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });
}
