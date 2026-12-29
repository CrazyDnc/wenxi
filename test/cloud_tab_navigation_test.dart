import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/main.dart';
import 'package:asterlink/ui/browser_page.dart';
import 'package:asterlink/ui/local_files_page.dart';
import 'package:path/path.dart' as p;

import 'browser_test_support.dart';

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

  testWidgets(
    'Cloud browser stays inside the tab with the bottom navigation',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      try {
        tester.view.physicalSize = const Size(393, 864);
        tester.view.devicePixelRatio = 1;
        await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 2));
        await _settle(tester);
        expect(find.text('网盘列表'), findsOneWidget);
        expect(find.byKey(const ValueKey('navigation-2')), findsOneWidget);

        await tester.tap(find.text('天翼网盘'));
        await _settle(tester);
        // The browser is embedded: its own title bar replaces the shell app
        // bar while the bottom navigation stays reachable.
        expect(find.byType(BrowserPage), findsOneWidget);
        expect(find.text('网盘列表'), findsNothing);
        expect(find.byKey(const ValueKey('navigation-2')), findsOneWidget);
        await _waitFor(
          tester,
          () => find.text('假期相册').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('假期相册'));
        await _settle(tester);
        await _waitFor(
          tester,
          () => find.text('旧目录视频.mp4').evaluate().isNotEmpty,
        );
        expect(find.byKey(const ValueKey('navigation-2')), findsOneWidget);

        // Back walks the directory stack, then leaves the browser.
        await tester.binding.handlePopRoute();
        await _settle(tester);
        expect(find.byType(BrowserPage), findsOneWidget);
        await tester.binding.handlePopRoute();
        await _settle(tester);
        await _waitFor(
          tester,
          () => find.byType(BrowserPage).evaluate().isEmpty,
        );
        expect(find.text('网盘列表'), findsOneWidget);
        expect(find.byKey(const ValueKey('navigation-2')), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        var closed = false;
        final close = fixture.close().whenComplete(() => closed = true);
        for (var i = 0; i < 300 && !closed; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await close;
      }
    },
  );

  testWidgets(
    '返回网盘列表 from a nested folder leaves the browser and shows the cloud list',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      try {
        tester.view.physicalSize = const Size(393, 864);
        tester.view.devicePixelRatio = 1;
        await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 2));
        await _settle(tester);
        await tester.tap(find.text('天翼网盘'));
        await _settle(tester);
        await _waitFor(
          tester,
          () => find.text('假期相册').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('假期相册'));
        await _settle(tester);
        await _waitFor(
          tester,
          () => find.text('旧目录视频.mp4').evaluate().isNotEmpty,
        );
        expect(
          find.byKey(const Key('browser-back-to-cloud-list')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('browser-back-to-cloud-list')));
        await _settle(tester);
        await _waitFor(
          tester,
          () => find.byType(BrowserPage).evaluate().isEmpty,
        );
        expect(find.text('网盘列表'), findsOneWidget);
        expect(find.byKey(const ValueKey('navigation-2')), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        var closed = false;
        final close = fixture.close().whenComplete(() => closed = true);
        for (var i = 0; i < 300 && !closed; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await close;
      }
    },
  );

  testWidgets(
    'Switching tabs keeps the embedded browser and the navigation',
    (tester) async {
      final fixture = await BrowserUiFixture.create();
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      try {
        tester.view.physicalSize = const Size(393, 864);
        tester.view.devicePixelRatio = 1;
        await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 2));
        await _settle(tester);
        await tester.tap(find.text('天翼网盘'));
        await _settle(tester);
        await _waitFor(
          tester,
          () => find.text('假期相册').evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(const ValueKey('navigation-4')));
        await tester.pump();
        await _waitFor(
          tester,
          () => find.byType(LocalFilesPage).evaluate().isNotEmpty,
        );
        expect(find.byKey(const ValueKey('navigation-4')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('navigation-2')));
        await tester.pump();
        // The embedded browser survived the tab switch.
        expect(find.byType(BrowserPage), findsOneWidget);
        expect(find.text('假期相册'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        var closed = false;
        final close = fixture.close().whenComplete(() => closed = true);
        for (var i = 0; i < 300 && !closed; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await close;
      }
    },
  );

  testWidgets('Bottom navigation stays visible during files selection', (
    tester,
  ) async {
    final fixture = await BrowserUiFixture.create();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    try {
      final saved = Directory(p.join(fixture.directory.path, 'saved'));
      await tester.runAsync(() async {
        await saved.create(recursive: true);
        await File(p.join(saved.path, 'notes.txt')).writeAsString('hello');
      });
      tester.view.physicalSize = const Size(393, 864);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 4));
      await _waitFor(tester, () => find.text('notes.txt').evaluate().isNotEmpty);
      expect(find.byKey(const ValueKey('navigation-4')), findsOneWidget);
      await tester.longPress(find.text('notes.txt'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 项'), findsOneWidget);
      expect(find.byKey(const ValueKey('navigation-4')), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      var closed = false;
      final close = fixture.close().whenComplete(() => closed = true);
      for (var i = 0; i < 300 && !closed; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await close;
    }
  });
}