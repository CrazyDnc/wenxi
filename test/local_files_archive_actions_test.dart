import 'dart:convert';
import 'dart:io';

import 'package:asterlink/archive/archive_format.dart';
import 'package:asterlink/ui/archive_extract_dialog.dart';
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
  fail('Timed out waiting for the expected widget or file');
}

Future<Directory> _savedDirectory(BrowserUiFixture fixture) async {
  final saved = Directory(p.join(fixture.directory.path, 'saved'));
  await saved.create(recursive: true);
  return saved;
}

void main() {
  testWidgets(
    'double-tapping an archive extracts it without opening a dialog',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      try {
        final saved = await tester.runAsync(() => _savedDirectory(fixture));
        await tester.runAsync(() async {
          await File(p.join(saved!.path, 'photos.zip')).writeAsBytes(
            testZipBytes([
              ('a.txt', utf8.encode('alpha')),
              ('nested/b.txt', utf8.encode('beta')),
            ]),
            flush: true,
          );
        });
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: LocalFilesPage(fixture.services))),
        );
        await _waitFor(
          tester,
          () => find.text('photos.zip').evaluate().isNotEmpty,
        );

        final row = find.byKey(const ValueKey('local-file-photos.zip'));
        await tester.tap(row);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(row);
        await tester.pump(const Duration(milliseconds: 400));

        await _waitFor(
          tester,
          () => find
              .byKey(const ValueKey('local-file-photos'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(ArchiveExtractDialog), findsNothing);
        expect(find.text('开始解压'), findsNothing);
        expect(find.text('暂不支持预览此类型的文件，可使用分享'), findsNothing);
        expect(
          await tester.runAsync(
            () => File(p.join(saved!.path, 'photos', 'a.txt')).readAsString(),
          ),
          'alpha',
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );

  testWidgets(
    'double-tapping uses the archive content even with an unknown suffix',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      try {
        final saved = await tester.runAsync(() => _savedDirectory(fixture));
        await tester.runAsync(() async {
          await File(p.join(saved!.path, 'hidden.dat')).writeAsBytes(
            testZipBytes([('a.txt', utf8.encode('alpha'))]),
            flush: true,
          );
        });
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: LocalFilesPage(fixture.services))),
        );
        await _waitFor(
          tester,
          () => find.text('hidden.dat').evaluate().isNotEmpty,
        );

        final row = find.byKey(const ValueKey('local-file-hidden.dat'));
        await tester.tap(row);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(row);
        await tester.pump(const Duration(milliseconds: 400));
        await _waitFor(
          tester,
          () => find
              .byKey(const ValueKey('local-file-hidden'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(ArchiveExtractDialog), findsNothing);
        expect(find.text('暂不支持预览此类型的文件，可使用分享'), findsNothing);
        expect(
          await tester.runAsync(
            () => File(p.join(saved!.path, 'hidden', 'a.txt')).readAsString(),
          ),
          'alpha',
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );

  testWidgets(
    'the file and folder rows offer 压缩 and archive extraction is direct',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      try {
        final saved = await tester.runAsync(() => _savedDirectory(fixture));
        await tester.runAsync(() async {
          await File(p.join(saved!.path, 'notes.zip')).writeAsBytes(
            testZipBytes([('a.txt', utf8.encode('alpha'))]),
            flush: true,
          );
        });
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: LocalFilesPage(fixture.services))),
        );
        await _waitFor(
          tester,
          () => find.text('notes.zip').evaluate().isNotEmpty,
        );

        expect(
          find.byKey(const ValueKey('local-file-action-notes.zip-extract')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('local-file-action-notes.zip-compress')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('local-file-action-notes.zip-extract')),
        );
        await tester.pump(const Duration(milliseconds: 500));

        await _waitFor(
          tester,
          () => find
              .byKey(const ValueKey('local-file-notes'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(ArchiveExtractDialog), findsNothing);

        expect(
          find.byKey(const ValueKey('local-file-action-notes-compress')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('local-file-action-notes-extract')),
          findsNothing,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );

  testWidgets('the compression format dialog selects ZIP or DZIP', (
    tester,
  ) async {
    final fixture = await BrowserUiFixture.create();
    try {
      final saved = await tester.runAsync(() => _savedDirectory(fixture));
      await tester.runAsync(
        () => File(p.join(saved!.path, 'note.txt')).writeAsString('hello'),
      );
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: LocalFilesPage(fixture.services))),
      );
      await _waitFor(tester, () => find.text('note.txt').evaluate().isNotEmpty);

      await tester.tap(
        find.byKey(const ValueKey('local-file-action-note.txt-compress')),
      );
      await tester.pumpAndSettle();

      expect(find.text('压缩格式'), findsOneWidget);
      final zipTile = find.byKey(const Key('local-files-compress-format-zip'));
      final dzipTile = find.byKey(
        const Key('local-files-compress-format-dzip'),
      );
      expect(zipTile, findsOneWidget);
      expect(dzipTile, findsOneWidget);
      expect(
        tester
            .widget<RadioGroup<ArchiveFormat>>(
              find.byType(RadioGroup<ArchiveFormat>),
            )
            .groupValue,
        ArchiveFormat.zip,
      );

      await tester.tap(dzipTile);
      await tester.pump();
      expect(
        tester
            .widget<RadioGroup<ArchiveFormat>>(
              find.byType(RadioGroup<ArchiveFormat>),
            )
            .groupValue,
        ArchiveFormat.dzip,
      );
      await tester.tap(find.byKey(const Key('local-files-compress-confirm')));
      await tester.pump();
      await _waitFor(
        tester,
        () => find.text('note.txt.dzip').evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('压缩格式'), findsNothing);
      expect(find.byType(ArchiveExtractDialog), findsNothing);
      expect(
        await tester.runAsync(
          () => File(p.join(saved!.path, 'note.txt.dzip')).openRead(0, 4).first,
        ),
        [0x55, 0x41, 0x03, 0x04],
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await fixture.close();
    }
  });

  testWidgets(
    'an encrypted archive asks for a password and then finishes without a result dialog',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      try {
        final saved = await tester.runAsync(() => _savedDirectory(fixture));
        await tester.runAsync(() async {
          await File(p.join(saved!.path, 'secret.zip')).writeAsBytes(
            testZipBytes([('a.txt', utf8.encode('alpha'))], password: 'secret'),
            flush: true,
          );
        });
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: LocalFilesPage(fixture.services))),
        );
        await _waitFor(
          tester,
          () => find.text('secret.zip').evaluate().isNotEmpty,
        );

        final row = find.byKey(const ValueKey('local-file-secret.zip'));
        await tester.tap(row);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(row);
        await tester.pump(const Duration(milliseconds: 400));

        final passwordField = find.byKey(
          const Key('local-files-archive-password'),
        );
        await _waitFor(tester, () => passwordField.evaluate().isNotEmpty);
        await tester.enterText(passwordField, 'wrong');
        await tester.tap(
          find.byKey(const Key('local-files-archive-password-submit')),
        );
        await tester.pump();
        await _waitFor(
          tester,
          () =>
              passwordField.evaluate().isNotEmpty &&
              find.text('密码不正确').evaluate().isNotEmpty,
        );
        await tester.enterText(passwordField, 'secret');
        await tester.tap(
          find.byKey(const Key('local-files-archive-password-submit')),
        );
        await tester.pump();

        await _waitFor(
          tester,
          () => find
              .byKey(const ValueKey('local-file-secret'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(ArchiveExtractDialog), findsNothing);
        expect(find.text('开始解压'), findsNothing);
        expect(
          await tester.runAsync(
            () => File(p.join(saved!.path, 'secret', 'a.txt')).readAsString(),
          ),
          'alpha',
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.close();
      }
    },
  );
}
