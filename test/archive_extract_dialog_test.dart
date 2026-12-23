import 'dart:convert';
import 'dart:io';

import 'package:asterlink/ui/archive_extract_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'archive_test_support.dart';

void main() {
  testWidgets(
    'dialog lists a dzip, extracts it and reports the finished folder',
    (tester) async {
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

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArchiveExtractDialog(
              archivePath: archivePath,
              parentDirectory: temp.path,
              folderName: 'photos',
            ),
          ),
        ),
      );
      for (var attempt = 0; attempt < 100; attempt++) {
        if (find.text('开始解压').evaluate().isNotEmpty) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }

      expect(find.textContaining('DZIP'), findsOneWidget);
      expect(find.textContaining('2 个文件'), findsOneWidget);
      expect(find.text('开始解压'), findsOneWidget);

      await tester.tap(find.text('开始解压'));
      await tester.pump();
      var finished = false;
      for (var attempt = 0; attempt < 200 && !finished; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        finished = find.text('已解压 2 个文件').evaluate().isNotEmpty;
      }
      expect(finished, isTrue);
      expect(find.text('查看文件'), findsOneWidget);
      expect(
        await tester.runAsync(
          () => File(p.join(temp.path, 'photos', 'a.txt')).readAsString(),
        ),
        'alpha',
      );
      expect(
        await tester.runAsync(
          () => File(
            p.join(temp.path, 'photos', 'nested', 'b.txt'),
          ).readAsString(),
        ),
        'beta',
      );
    },
  );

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
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ArchiveExtractDialog(
            archivePath: archivePath,
            parentDirectory: temp.path,
            folderName: 'note',
          ),
        ),
      ),
    );
    for (var attempt = 0; attempt < 100; attempt++) {
      if (find.text('关闭').evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(find.text('不是支持的压缩包格式'), findsOneWidget);
    expect(find.text('开始解压'), findsNothing);
  });
}
