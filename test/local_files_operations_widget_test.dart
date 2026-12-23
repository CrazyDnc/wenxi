import 'dart:io';

import 'package:asterlink/ui/local_files_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'browser_test_support.dart';

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

void main() {
  Future<(BrowserUiFixture, Directory)> create(WidgetTester tester) async {
    final fixture = await BrowserUiFixture.create();
    final saved = Directory(p.join(fixture.directory.path, 'saved'));
    await tester.runAsync(() => saved.create(recursive: true));
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: LocalFilesPage(fixture.services))),
    );
    await _waitFor(
      tester,
      () =>
          find.byKey(const Key('local-files-refresh')).evaluate().isNotEmpty &&
          find.byType(CircularProgressIndicator).evaluate().isEmpty,
    );
    return (fixture, saved);
  }

  testWidgets('the add menu creates a new folder', (tester) async {
    final (fixture, saved) = await create(tester);
    try {
      await tester.tap(find.byKey(const Key('local-files-add')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('新建文件夹'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'docs');
      await tester.tap(find.text('确定'));
      await tester.pump();
      await _waitFor(
        tester,
        () =>
            find.byType(AlertDialog).evaluate().isEmpty &&
            find.text('docs').evaluate().isNotEmpty,
      );
      expect(
        await tester.runAsync(
          () => Directory(p.join(saved.path, 'docs')).exists(),
        ),
        isTrue,
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets(
    'the file menu renames, moves, deletes and has no open-with entry',
    (tester) async {
      final (fixture, saved) = await create(tester);
      try {
        await tester.runAsync(() async {
          await File(p.join(saved.path, 'a.txt')).writeAsString('a');
          await Directory(p.join(saved.path, 'one')).create();
          await Directory(p.join(saved.path, 'two')).create();
        });
        await tester.tap(find.byKey(const Key('local-files-refresh')));
        await _waitFor(tester, () => find.text('a.txt').evaluate().isNotEmpty);

        await tester.tap(find.byKey(const ValueKey('local-file-menu-a.txt')));
        await tester.pumpAndSettle();
        expect(find.text('用其他应用打开'), findsNothing);
        await tester.tap(find.text('重命名'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'b.txt');
        await tester.tap(find.text('确定'));
        await tester.pump();
        await _waitFor(
          tester,
          () =>
              find.byType(AlertDialog).evaluate().isEmpty &&
              find.text('b.txt').evaluate().isNotEmpty,
        );
        expect(File(p.join(saved.path, 'b.txt')).existsSync(), isTrue);

        await tester.tap(find.byKey(const ValueKey('local-file-menu-b.txt')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移动到…'));
        await tester.pump();
        await _waitFor(
          tester,
          () => find
              .byKey(const ValueKey('move-folder-two'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.byKey(const ValueKey('move-folder-two')));
        await tester.pump();
        await _waitFor(tester, () => find.text('没有子文件夹').evaluate().isNotEmpty);
        await tester.tap(find.byKey(const Key('local-files-move-here')));
        await tester.pump();
        await _waitFor(
          tester,
          () =>
              find.byType(AlertDialog).evaluate().isEmpty &&
              find.text('b.txt').evaluate().isEmpty,
        );
        expect(File(p.join(saved.path, 'two', 'b.txt')).existsSync(), isTrue);
        await _waitFor(
          tester,
          () => find
              .byKey(const ValueKey('local-file-menu-two'))
              .evaluate()
              .isNotEmpty,
        );

        await tester.tap(find.byKey(const ValueKey('local-file-menu-two')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除'));
        await tester.pumpAndSettle();
        expect(find.text('删除 1 项？'), findsOneWidget);
        await tester.tap(find.text('删除').last);
        await tester.pump();
        await _waitFor(
          tester,
          () =>
              find.byType(AlertDialog).evaluate().isEmpty &&
              find.text('two').evaluate().isEmpty,
        );
        expect(Directory(p.join(saved.path, 'two')).existsSync(), isFalse);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );

  testWidgets('long-press selects several files and deletes them together', (
    tester,
  ) async {
    final (fixture, saved) = await create(tester);
    try {
      await tester.runAsync(() async {
        for (final name in ['a.txt', 'b.txt', 'c.txt']) {
          await File(p.join(saved.path, name)).writeAsString(name);
        }
      });
      await tester.tap(find.byKey(const Key('local-files-refresh')));
      await _waitFor(tester, () => find.text('a.txt').evaluate().isNotEmpty);

      await tester.longPress(find.byKey(const ValueKey('local-file-a.txt')));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 项'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('local-file-b.txt')));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 项'), findsOneWidget);
      await tester.tap(find.byKey(const Key('local-files-delete-selected')));
      await tester.pumpAndSettle();
      expect(find.text('删除 2 项？'), findsOneWidget);
      await tester.tap(find.text('删除').last);
      await tester.pumpAndSettle();
      await _waitFor(tester, () => find.text('a.txt').evaluate().isEmpty);
      expect(File(p.join(saved.path, 'a.txt')).existsSync(), isFalse);
      expect(File(p.join(saved.path, 'b.txt')).existsSync(), isFalse);
      expect(File(p.join(saved.path, 'c.txt')).existsSync(), isTrue);
      expect(find.text('已选 2 项'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets(
    'tapping an unknown file explains instead of opening another app',
    (tester) async {
      final (fixture, saved) = await create(tester);
      try {
        await tester.runAsync(
          () => File(p.join(saved.path, 'data.bin')).writeAsString('x'),
        );
        await tester.tap(find.byKey(const Key('local-files-refresh')));
        await _waitFor(
          tester,
          () => find.text('data.bin').evaluate().isNotEmpty,
        );
        await tester.tap(find.byKey(const ValueKey('local-file-data.bin')));
        await tester.pumpAndSettle();
        expect(find.text('暂不支持预览此类型的文件，可使用分享'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );
}
