import 'dart:io';

import 'package:asterlink/app_services.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/domain/downloads.dart';
import 'package:asterlink/domain/models.dart';
import 'package:asterlink/main.dart';
import 'package:asterlink/ui/downloads_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support.dart';

Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 100 && !ready(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  expect(ready(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(AppServices, Directory)> servicesWithFolder(
    WidgetTester tester,
  ) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('wenxi-transfer-nav-'),
    ))!;
    final services = (await tester.runAsync(() async {
      final value = AppServices(
        controlEnabled: false,
        store: StateStore.memory({
          'settings': {'theme': 'Light'},
          'tasks': [
            for (final (name, status) in [
              ('a.jpg', DownloadStatus.completed),
              ('b.jpg', DownloadStatus.paused),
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
      await value.initialize();
      return value;
    }))!;
    return (services, root);
  }

  Future<void> cleanup(
    WidgetTester tester,
    AppServices services,
    Directory root,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    var closed = false;
    final close = services.close().whenComplete(() => closed = true);
    for (var i = 0; i < 300 && !closed; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await close;
    if (root.existsSync()) root.deleteSync(recursive: true);
  }

  testWidgets(
    'Download folder view stays inside the tab with the bottom navigation',
    (tester) async {
      final (services, root) = await servicesWithFolder(tester);
      tester.view.physicalSize = const Size(393, 864);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      try {
        await tester.pumpWidget(AsterLinkApp(services, initialTab: 3));
        await _settle(tester);
        expect(find.text('传输管理'), findsOneWidget);
        final row = find.byKey(
          const ValueKey<(String, Object)>(('download-folder', 'album')),
        );
        await _waitFor(tester, () => row.evaluate().isNotEmpty);

        await tester.tap(row);
        await _settle(tester);
        // The folder view is embedded: its own title bar replaces the shell
        // app bar while the bottom navigation stays reachable.
        expect(find.text('相册'), findsOneWidget);
        expect(find.text('传输管理'), findsNothing);
        expect(find.byKey(const ValueKey('navigation-3')), findsOneWidget);
        expect(find.byKey(const ValueKey('navigation-4')), findsOneWidget);
        expect(
          find.byType(DownloadsPage, skipOffstage: false),
          findsNWidgets(2),
        );

        // System back leaves the folder first, not the tab.
        await tester.binding.handlePopRoute();
        await _settle(tester);
        expect(find.text('传输管理'), findsOneWidget);
        expect(find.widgetWithText(AppBar, '相册'), findsNothing);
        expect(find.byKey(const ValueKey('navigation-3')), findsOneWidget);

        // A notification jump lands on the list even from inside a folder.
        await tester.tap(row);
        await _settle(tester);
        expect(find.widgetWithText(AppBar, '相册'), findsOneWidget);
        services.requestDownloadManager();
        await _settle(tester);
        expect(find.text('传输管理'), findsOneWidget);
        expect(find.widgetWithText(AppBar, '相册'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await cleanup(tester, services, root);
      }
    },
  );

  testWidgets('Download folder view keeps the desktop rail visible', (
    tester,
  ) async {
    final (services, root) = await servicesWithFolder(tester);
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    try {
      await tester.pumpWidget(AsterLinkApp(services, initialTab: 3));
      await _settle(tester);
      expect(find.byKey(const Key('navigation-rail-surface')), findsOneWidget);
      final row = find.byKey(
        const ValueKey<(String, Object)>(('download-folder', 'album')),
      );
      await _waitFor(tester, () => row.evaluate().isNotEmpty);

      await tester.tap(row);
      await _settle(tester);
      expect(find.widgetWithText(AppBar, '相册'), findsOneWidget);
      expect(find.text('传输管理'), findsNothing);
      expect(find.byKey(const Key('navigation-rail-surface')), findsOneWidget);
      expect(find.byKey(const ValueKey('navigation-4')), findsOneWidget);

      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.text('传输管理'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await cleanup(tester, services, root);
    }
  });
}
