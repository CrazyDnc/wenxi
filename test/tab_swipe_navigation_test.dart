import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/core/json.dart';
import 'package:asterlink/main.dart';
import 'package:asterlink/ui/app_navigation.dart';
import 'package:asterlink/ui/browser_page.dart';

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

Future<void> _close(WidgetTester tester, BrowserUiFixture fixture) async {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('mobile swipe walks cloud directories back and forward', (
    tester,
  ) async {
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
      await _waitFor(tester, () => find.text('假期相册').evaluate().isNotEmpty);
      await tester.tap(find.text('假期相册'));
      await _settle(tester);
      await _waitFor(
        tester,
        () => find.text('旧目录视频.mp4').evaluate().isNotEmpty,
      );

      final area = find.byKey(const Key('main-page-swipe-area'));
      // Right swipe goes back to the parent directory, staying in the tab.
      await tester.drag(area, const Offset(300, 0));
      await _settle(tester);
      await _waitFor(tester, () => find.text('假期相册').evaluate().isNotEmpty);
      expect(find.text('旧目录视频.mp4'), findsNothing);
      expect(find.byType(BrowserPage), findsOneWidget);
      expect(
        tester.widget<AppNavigation>(find.byType(AppNavigation)).selectedIndex,
        2,
      );

      // Left swipe goes forward into the directory just left.
      await tester.drag(area, const Offset(-300, 0));
      await _settle(tester);
      await _waitFor(
        tester,
        () => find.text('旧目录视频.mp4').evaluate().isNotEmpty,
      );

      // Back twice leaves the directory then the browser, still in the tab.
      await tester.drag(area, const Offset(300, 0));
      await _settle(tester);
      await tester.drag(area, const Offset(300, 0));
      await _settle(tester);
      await _waitFor(
        tester,
        () => find.byType(BrowserPage).evaluate().isEmpty,
      );
      expect(find.text('网盘列表'), findsOneWidget);

      // Forward rebuilds the popped browser route.
      await tester.drag(area, const Offset(-300, 0));
      await _settle(tester);
      await _waitFor(tester, () => find.byType(BrowserPage).evaluate().isNotEmpty);
      expect(find.text('假期相册'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await _close(tester, fixture);
    }
  });

  testWidgets('desktop swipe stays in the tab instead of switching', (tester) async {
    final fixture = await BrowserUiFixture.create();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 2));
      await _settle(tester);
      // At the account list root there is no history, so swipes do nothing.
      await tester.drag(
        find.byKey(const Key('main-page-swipe-area')),
        const Offset(-260, 0),
      );
      await _settle(tester);
      await tester.drag(
        find.byKey(const Key('main-page-swipe-area')),
        const Offset(260, 0),
      );
      await _settle(tester);
      expect(
        tester.widget<AppNavigation>(find.byType(AppNavigation)).selectedIndex,
        2,
      );
      expect(find.text('网盘列表'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = previousPlatform;
      await _close(tester, fixture);
    }
  });

  testWidgets('long-press drag reorders the cloud list and persists', (
    tester,
  ) async {
    final fixture = await BrowserUiFixture.create();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    try {
      tester.view.physicalSize = const Size(393, 864);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 2));
      await _settle(tester);
      expect(find.text('夸克网盘'), findsOneWidget);

      final from = tester.getCenter(find.text('夸克网盘'));
      final to = tester.getCenter(find.text('光鸭云盘'));
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump(const Duration(milliseconds: 800));
      final end = from + Offset(0, to.dy - from.dy + 8);
      for (var step = 1; step <= 6; step++) {
        await gesture.moveTo(Offset.lerp(from, end, step / 6)!);
        await tester.pump(const Duration(milliseconds: 80));
      }
      await tester.pump(const Duration(milliseconds: 400));
      await gesture.up();
      await _settle(tester);
      await tester.runAsync(() => fixture.services.store.flush());
      await tester.pump();

      expect(
        (fixture.services.store.data.obj('cloudListPreferences')['order']
                as List)
            .take(3),
        ['pan123', 'guangya', 'quark'],
      );
      // A plain tap still opens the drive instead of reordering.
      expect(find.text('网盘列表'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await _close(tester, fixture);
    }
  });
}
