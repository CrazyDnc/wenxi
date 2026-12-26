import 'dart:io';

import 'package:asterlink/platform/windows_actions.dart';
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

  testWidgets('tapping an unknown file stays silent', (tester) async {
    final (fixture, saved) = await create(tester);
    try {
      await tester.runAsync(
        () => File(p.join(saved.path, 'data.bin')).writeAsString('x'),
      );
      await tester.tap(find.byKey(const Key('local-files-refresh')));
      await _waitFor(tester, () => find.text('data.bin').evaluate().isNotEmpty);
      await tester.tap(find.byKey(const ValueKey('local-file-data.bin')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('暂不支持预览此类型的文件，可使用分享'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byKey(const ValueKey('local-file-data.bin')), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets('selection bar moves several files into a folder', (
    tester,
  ) async {
    final (fixture, saved) = await create(tester);
    try {
      await tester.runAsync(() async {
        await File(p.join(saved.path, 'a.txt')).writeAsString('a');
        await File(p.join(saved.path, 'b.txt')).writeAsString('b');
        await Directory(p.join(saved.path, 'two')).create();
      });
      await tester.tap(find.byKey(const Key('local-files-refresh')));
      await _waitFor(tester, () => find.text('a.txt').evaluate().isNotEmpty);
      await tester.longPress(find.byKey(const ValueKey('local-file-a.txt')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-file-b.txt')));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 项'), findsOneWidget);
      expect(
        find.byKey(const Key('local-files-copy-selected')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('local-files-rename-selected')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('local-files-move-selected')));
      await tester.pump();
      await _waitFor(
        tester,
        () =>
            find.byKey(const ValueKey('move-folder-two')).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('move-folder-two')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('local-files-move-here')));
      await tester.pump();
      await _waitFor(tester, () => find.text('已移动 2 项').evaluate().isNotEmpty);
      expect(File(p.join(saved.path, 'two', 'a.txt')).existsSync(), isTrue);
      expect(find.text('已选 2 项'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets('selection bar copies several files into a folder', (
    tester,
  ) async {
    final (fixture, saved) = await create(tester);
    try {
      await tester.runAsync(() async {
        await File(p.join(saved.path, 'a.txt')).writeAsString('a');
        await File(p.join(saved.path, 'b.txt')).writeAsString('b');
        await Directory(p.join(saved.path, 'two')).create();
      });
      await tester.tap(find.byKey(const Key('local-files-refresh')));
      await _waitFor(tester, () => find.text('a.txt').evaluate().isNotEmpty);
      await tester.longPress(find.byKey(const ValueKey('local-file-a.txt')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-file-b.txt')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('local-files-copy-selected')));
      await tester.pump();
      await _waitFor(tester, () => find.text('复制到').evaluate().isNotEmpty);
      expect(find.text('复制到'), findsOneWidget);
      await _waitFor(
        tester,
        () =>
            find.byKey(const ValueKey('move-folder-two')).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('move-folder-two')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('local-files-move-here')));
      await tester.pump();
      await _waitFor(tester, () => find.text('已复制 2 项').evaluate().isNotEmpty);
      expect(find.text('已选 2 项'), findsNothing);
      expect(File(p.join(saved.path, 'two', 'b.txt')).existsSync(), isTrue);
      expect(File(p.join(saved.path, 'a.txt')).existsSync(), isTrue);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets('selection bar renames several files with a sequence', (
    tester,
  ) async {
    final (fixture, saved) = await create(tester);
    try {
      await tester.runAsync(() async {
        await File(p.join(saved.path, 'a.txt')).writeAsString('a');
        await File(p.join(saved.path, 'b.txt')).writeAsString('b');
      });
      await tester.tap(find.byKey(const Key('local-files-refresh')));
      await _waitFor(tester, () => find.text('a.txt').evaluate().isNotEmpty);
      await tester.longPress(find.byKey(const ValueKey('local-file-a.txt')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-file-b.txt')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('local-files-rename-selected')));
      await tester.pumpAndSettle();
      expect(find.text('批量重命名'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('local-files-batch-rename-base')),
        'pic',
      );
      await tester.pump();
      expect(find.text('a.txt  →  pic1.txt'), findsOneWidget);
      expect(find.text('b.txt  →  pic2.txt'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('local-files-batch-rename-confirm')),
      );
      await tester.pump();
      await _waitFor(tester, () => find.text('已重命名 2 项').evaluate().isNotEmpty);
      expect(File(p.join(saved.path, 'pic1.txt')).existsSync(), isTrue);
      expect(File(p.join(saved.path, 'a.txt')).existsSync(), isFalse);
      expect(find.text('已选 2 项'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets('the file menu offers reveal only on desktop platforms', (
    tester,
  ) async {
    final (fixture, saved) = await create(tester);
    try {
      await tester.runAsync(
        () => File(p.join(saved.path, 'a.txt')).writeAsString('a'),
      );
      await tester.tap(find.byKey(const Key('local-files-refresh')));
      await _waitFor(tester, () => find.text('a.txt').evaluate().isNotEmpty);
      await tester.tap(find.byKey(const ValueKey('local-file-menu-a.txt')));
      await tester.pumpAndSettle();
      if (Platform.isWindows || Platform.isMacOS) {
        expect(find.text('打开位置'), findsOneWidget);
      } else {
        expect(find.text('打开位置'), findsNothing);
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets(
    'the file menu reveals the entry in Explorer on Windows',
    (tester) async {
      final calls = <(String, List<String>)>[];
      final fixture = await BrowserUiFixture.create(
        windowsActions: WindowsActions(
          supported: true,
          start: (command, arguments) async => calls.add((command, arguments)),
          run: (_, _) async => fail('Widget must not really run system commands'),
        ),
      );
      try {
        final saved = Directory(p.join(fixture.directory.path, 'saved'));
        await tester.runAsync(() async {
          await saved.create(recursive: true);
          await File(p.join(saved.path, 'a.txt')).writeAsString('a');
        });
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: LocalFilesPage(fixture.services))),
        );
        await _waitFor(tester, () => find.text('a.txt').evaluate().isNotEmpty);
        await tester.tap(find.byKey(const ValueKey('local-file-menu-a.txt')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('打开位置'));
        await tester.pumpAndSettle();
        expect(calls.single.$1, 'explorer.exe');
        expect(calls.single.$2, ['/select,', p.join(saved.path, 'a.txt')]);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
    skip: !Platform.isWindows,
  );
}
