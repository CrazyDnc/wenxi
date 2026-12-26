import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:asterlink/app_services.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/domain/downloads.dart';
import 'package:asterlink/domain/models.dart';
import 'package:asterlink/platform/completed_file_actions.dart';
import 'package:asterlink/platform/file_access.dart';
import 'package:asterlink/ui/downloads_page.dart';
import 'support.dart';

class _FileActions extends CompletedFileActions {
  final calls = <(String, String, String)>[];
  Completer<void>? pending;
  @override
  Future<void> share(String path, String name, {Rect? origin}) async {
    calls.add(('share', path, name));
    expect(origin, isNotNull);
    expect(origin!.isEmpty, isFalse);
    if (pending != null) await pending!.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<
    ({
      AppServices services,
      FakeFiles files,
      _FileActions actions,
      List<String> played,
    })
  >
  render(
    WidgetTester tester, {
    Size size = const Size(393, 864),
    double textScale = 1,
  }) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('wenxi-file-actions-'),
    ))!;
    final files = FakeFiles(Directory('${root.path}/saved'));
    final actions = _FileActions();
    final played = <String>[];
    final services = (await tester.runAsync(() async {
      final value = AppServices(
        controlEnabled: false,
        store: StateStore.memory({
          'tasks': [
            for (final name in [
              'movie.mp4',
              'app.apk',
              'notes.txt',
              'archive.zip',
            ])
              DownloadTask(
                id: name.replaceAll('.', '-'),
                spec: DownloadSpec(
                  url: 'https://example.test/$name',
                  fileName: name,
                ),
                createdAt: 1,
                status: DownloadStatus.completed,
                savedPath: '${root.path}/$name',
              ).toJson(),
            const DownloadTask(
              id: 'unfinished',
              spec: DownloadSpec(
                url: 'https://example.test/pending',
                fileName: 'pending.mp4',
              ),
              createdAt: 0,
              status: DownloadStatus.paused,
            ).toJson(),
          ],
        }),
        dataDirectory: root,
        cacheDirectory: Directory('${root.path}/cache'),
        transport: FakeNative(),
        files: files,
        http: FakeHttp(),
        platformFeatures: false,
      );
      await value.downloads.initialize();
      return value;
    }))!;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DownloadsPage(
            services,
            fileActions: actions,
            onPlay: (task) async => played.add(task.id),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      if (actions.pending?.isCompleted == false) actions.pending!.complete();
      actions.pending = null;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await services.close();
        await root.delete(recursive: true);
      });
    });
    return (services: services, files: files, actions: actions, played: played);
  }

  Future<void> choose(WidgetTester tester, String id, String label) async {
    await tester.tap(
      find.byKey(ValueKey('download-file-actions-${id.replaceAll('.', '-')}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Completed APK, video, text and archives expose sharing but not app selection',
    (tester) async {
      final fixture = await render(tester);
      for (final name in ['app.apk', 'movie.mp4', 'notes.txt', 'archive.zip']) {
        await choose(tester, name, '分享文件');
        expect(fixture.actions.calls.last.$1, 'share');
        expect(fixture.actions.calls.last.$3, name);
      }
      await tester.tap(
        find.byKey(const ValueKey('download-file-actions-app-apk')),
      );
      await tester.pumpAndSettle();
      expect(find.text('用其他应用打开'), findsNothing);
      expect(find.text('分享文件'), findsOneWidget);
      Navigator.of(tester.element(find.text('分享文件'))).pop();
      await tester.pumpAndSettle();
      expect(fixture.played, isEmpty);
      expect(
        find.byKey(const ValueKey('download-file-actions-unfinished')),
        findsNothing,
      );
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Details still offer sharing while the existing video play button plays',
    (tester) async {
      final fixture = await render(tester);
      await tester.tap(find.byKey(const ValueKey('download-row-movie-mp4')));
      await tester.pumpAndSettle();
      expect(find.text('分享文件'), findsWidgets);
      expect(find.text('用其他应用打开'), findsNothing);
      Navigator.of(tester.element(find.text('分享文件').first)).pop();
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('download-primary-action-movie-mp4')),
      );
      await tester.pumpAndSettle();
      expect(fixture.played, ['movie-mp4']);
    },
  );

  testWidgets('Missing or newly removed files never get sent to another app', (
    tester,
  ) async {
    final fixture = await render(tester);
    await tester.tap(
      find.byKey(const ValueKey('download-file-actions-app-apk')),
    );
    await tester.pumpAndSettle();
    fixture.files.availability[fixture.services.downloads
            .task('app-apk')!
            .savedPath!] =
        FileAvailability.missing;
    await tester.tap(find.text('分享文件'));
    await tester.pumpAndSettle();
    expect(fixture.actions.calls, isEmpty);
    expect(
      find.byKey(const ValueKey('download-file-actions-app-apk')),
      findsNothing,
    );
    expect(find.text('用其他应用打开'), findsNothing);
    expect(find.text('移除下载记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Pending system sharing keeps the page usable without opening a second share dialog',
    (tester) async {
      final fixture = await render(tester);
      fixture.actions.pending = Completer<void>();
      await choose(tester, 'app.apk', '分享文件');
      expect(find.byType(AlertDialog), findsNothing);
      await choose(tester, 'movie.mp4', '分享文件');
      expect(fixture.actions.calls, hasLength(1));
      fixture.actions.pending!.complete();
      fixture.actions.pending = null;
      await tester.pumpAndSettle();
      await choose(tester, 'movie.mp4', '分享文件');
      expect(fixture.actions.calls, hasLength(2));
    },
  );

  testWidgets(
    'More file actions remain reachable on narrow screens with large text',
    (tester) async {
      await render(tester, size: const Size(320, 700), textScale: 1.8);
      await choose(tester, 'app.apk', '分享文件');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('completed zip downloads offer the local extract action', (
    tester,
  ) async {
    await render(tester);
    await tester.tap(
      find.byKey(const ValueKey('download-file-actions-app-apk')),
    );
    await tester.pumpAndSettle();
    expect(find.text('解压…'), findsNothing);
    expect(find.text('用其他应用打开'), findsNothing);
    Navigator.of(tester.element(find.text('分享文件'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('download-file-actions-archive-zip')),
    );
    await tester.pumpAndSettle();
    expect(find.text('解压…'), findsOneWidget);
  });

  testWidgets('Completed downloads jump to their directory in the files tab', (
    tester,
  ) async {
    final fixture = await render(tester);
    final before = fixture.services.localFilesNavigation.value;
    await choose(tester, 'movie.mp4', '去文件页');
    final task = fixture.services.downloads.task('movie-mp4')!;
    expect(fixture.services.localFilesNavigation.value, before + 1);
    expect(fixture.services.localFilesTarget, p.dirname(task.savedPath!));
    expect(tester.takeException(), isNull);
  });

  Future<(AppServices, Directory)> renderFolder(
    WidgetTester tester, {
    required bool allDone,
  }) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('wenxi-folder-actions-'),
    ))!;
    final services = (await tester.runAsync(() async {
      final value = AppServices(
        controlEnabled: false,
        store: StateStore.memory({
          'tasks': [
            for (final (name, status) in [
              ('a.jpg', DownloadStatus.completed),
              ('b.jpg', allDone
                  ? DownloadStatus.completed
                  : DownloadStatus.paused),
            ])
              DownloadTask(
                id: name.replaceAll('.', '-'),
                spec: DownloadSpec(
                  url: 'https://example.test/$name',
                  fileName: name,
                  relativePath: '相册',
                  folderBatchId: 'album',
                ),
                createdAt: 1,
                status: status,
                savedPath: p.join(root.path, '相册', name),
              ).toJson(),
          ],
        }),
        dataDirectory: root,
        cacheDirectory: Directory('${root.path}/cache'),
        transport: FakeNative(),
        files: FakeFiles(Directory('${root.path}/saved')),
        http: FakeHttp(),
        platformFeatures: false,
      );
      await value.downloads.initialize();
      return value;
    }))!;
    tester.view.physicalSize = const Size(393, 864);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DownloadsPage(services)),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await services.close();
        await root.delete(recursive: true);
      });
    });
    return (services, root);
  }

  testWidgets(
    'Completed folder groups jump to their directory from the context menu',
    (tester) async {
      final (services, root) = await renderFolder(tester, allDone: true);
      final row = find.byKey(
        const ValueKey<(String, Object)>(('download-folder', 'album')),
      );
      expect(row, findsOneWidget);
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await mouse.down(tester.getCenter(row));
      await mouse.up();
      await tester.pumpAndSettle();
      expect(find.text('查看文件夹任务'), findsOneWidget);
      expect(find.text('去文件页'), findsOneWidget);
      final before = services.localFilesNavigation.value;
      await tester.tap(find.text('去文件页'));
      await tester.pumpAndSettle();
      expect(services.localFilesNavigation.value, before + 1);
      expect(services.localFilesTarget, p.join(root.path, '相册'));
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Unfinished folder groups do not offer the files tab jump',
    (tester) async {
      final (_, _) = await renderFolder(tester, allDone: false);
      final row = find.byKey(
        const ValueKey<(String, Object)>(('download-folder', 'album')),
      );
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await mouse.down(tester.getCenter(row));
      await mouse.up();
      await tester.pumpAndSettle();
      expect(find.text('查看文件夹任务'), findsOneWidget);
      expect(find.text('去文件页'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
