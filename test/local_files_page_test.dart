import 'dart:io';

import 'package:asterlink/main.dart';
import 'package:asterlink/ui/app_navigation.dart';
import 'package:asterlink/ui/local_files_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'browser_test_support.dart';

Future<void> _waitForFiles(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

void main() {
  test('bottom navigation includes Files before Mine and keeps ids stable', () {
    expect(AppNavigation.destinations.map((entry) => entry.$1).toList(), [
      '解析',
      '资源',
      '网盘',
      '传输',
      '文件',
      '我的',
    ]);
    expect(AppNavigation.visibleIndices(), [0, 1, 2, 3, 4, 5]);
    expect(AppNavigation.visibleIndices(hideResources: true), [0, 2, 3, 4, 5]);
  });

  testWidgets(
    'lists the downloads root, hides staging directories and opens folders',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      try {
        final saved = Directory(p.join(fixture.directory.path, 'saved'));
        await tester.runAsync(() async {
          await saved.create(recursive: true);
          await Directory(p.join(saved.path, 'nested')).create();
          await File(
            p.join(saved.path, 'nested', 'inner.txt'),
          ).writeAsString('inner');
          await File(p.join(saved.path, 'notes.txt')).writeAsString('hello');
          await Directory(
            p.join(saved.path, '.asterlink-archive-leftover'),
          ).create();
          await File(p.join(saved.path, '.hidden')).writeAsString('hidden');
        });
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: LocalFilesPage(fixture.services))),
        );
        await _waitForFiles(tester, find.text('notes.txt'));
        expect(find.text('notes.txt'), findsOneWidget);
        expect(find.text('nested'), findsOneWidget);
        expect(find.text('.asterlink-archive-leftover'), findsNothing);
        expect(find.text('.hidden'), findsNothing);
        expect(find.byKey(const Key('local-files-refresh')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('local-file-nested')));
        await _waitForFiles(tester, find.text('inner.txt'));
        expect(find.text('inner.txt'), findsOneWidget);
        expect(find.byKey(const Key('local-files-up')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('local-files-crumb-1')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('local-files-crumb-0')));
        await _waitForFiles(tester, find.text('notes.txt'));
        expect(find.text('notes.txt'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );

  testWidgets('a requested directory is opened even outside the default root', (
    tester,
  ) async {
    final fixture = await BrowserUiFixture.create();
    try {
      final saved = Directory(p.join(fixture.directory.path, 'saved'));
      final other = Directory(p.join(fixture.directory.path, 'custom'));
      await tester.runAsync(() async {
        await saved.create(recursive: true);
        await other.create(recursive: true);
        await File(p.join(other.path, 'report.txt')).writeAsString('report');
      });
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: LocalFilesPage(fixture.services))),
      );
      await _waitForFiles(tester, find.text('还没有本地文件\n下载或解压的文件会出现在这里'));
      fixture.services.requestLocalFiles(other.path);
      await _waitForFiles(tester, find.text('report.txt'));
      expect(find.text('report.txt'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets(
    'the Files tab is reachable from the bottom bar and Mine moved to 5',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      try {
        final saved = Directory(p.join(fixture.directory.path, 'saved'));
        await tester.runAsync(() async {
          await saved.create(recursive: true);
          await File(p.join(saved.path, 'from-tab.txt')).writeAsString('tab');
        });
        await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 4));
        await tester.pump();
        await _waitForFiles(tester, find.text('from-tab.txt'));
        expect(
          find.byKey(const PageStorageKey('local-files-page')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('navigation-4')), findsOneWidget);
        expect(find.byKey(const ValueKey('navigation-5')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('navigation-5')));
        await tester.pumpAndSettle();
        expect(find.byKey(const PageStorageKey('mine')), findsOneWidget);
        expect(
          find.byKey(const PageStorageKey('local-files-page')),
          findsNothing,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );

  testWidgets(
    'selection mode hides the floating navigation and restores it on exit',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      try {
        final saved = Directory(p.join(fixture.directory.path, 'saved'));
        await tester.runAsync(() async {
          await saved.create(recursive: true);
          await File(p.join(saved.path, 'note.txt')).writeAsString('note');
        });
        await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 4));
        await tester.pump();
        await _waitForFiles(tester, find.text('note.txt'));
        expect(find.byKey(const ValueKey('navigation-4')), findsOneWidget);
        expect(
          find.byKey(const Key('local-files-delete-selected')),
          findsNothing,
        );

        await tester.longPress(
          find.byKey(const ValueKey('local-file-note.txt')),
        );
        await tester.pumpAndSettle();
        expect(find.text('已选 1 项'), findsOneWidget);
        expect(
          find.byKey(const Key('local-files-delete-selected')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('navigation-4')), findsNothing);

        await tester.drag(
          find.byKey(const Key('main-page-swipe-area')),
          const Offset(-300, 0),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const PageStorageKey('local-files-page')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('local-files-selection-close')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('navigation-4')), findsOneWidget);
        expect(find.text('已选 1 项'), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );
}
