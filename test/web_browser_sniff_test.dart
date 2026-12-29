import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/main.dart';
import 'package:asterlink/ui/app_navigation.dart';
import 'package:asterlink/ui/web_browser_page.dart';

import 'browser_test_support.dart';
import 'webview_mock_support.dart';

void main() {
  group('isStreamUrl', () {
    test('matches HLS and DASH manifests by path', () {
      expect(isStreamUrl('https://cdn.example.com/video/index.m3u8'), isTrue);
      expect(isStreamUrl('https://cdn.example.com/video/manifest.mpd'), isTrue);
      expect(
        isStreamUrl('https://cdn.example.com/v.m3u8?token=abc&expires=1'),
        isTrue,
      );
      expect(isStreamUrl('https://cdn.example.com/V.M3U8#frag'), isTrue);
    });

    test('matches by content type when the path has no extension', () {
      expect(
        isStreamUrl(
          'https://cdn.example.com/stream/123',
          contentType: 'application/vnd.apple.mpegurl',
        ),
        isTrue,
      );
      expect(
        isStreamUrl(
          'https://cdn.example.com/stream/123',
          contentType: 'application/dash+xml',
        ),
        isTrue,
      );
    });

    test('ignores ordinary files and pages', () {
      expect(isStreamUrl('https://cdn.example.com/video.mp4'), isFalse);
      expect(isStreamUrl('https://example.com/page.html'), isFalse);
      expect(isStreamUrl('https://example.com/m3u8/info'), isFalse);
      expect(
        isStreamUrl('https://example.com/stream', contentType: 'text/html'),
        isFalse,
      );
    });
  });

  group('streamSuggestedName', () {
    test('uses the page title for generic manifest names', () {
      expect(
        streamSuggestedName(
          'https://cdn.example.com/video/index.m3u8?token=1',
          pageTitle: '某部电影 - 在线观看',
        ),
        '某部电影 - 在线观看.m3u8',
      );
      expect(
        streamSuggestedName(
          'https://cdn.example.com/stream-800/master.m3u8',
          pageTitle: 'Big Buck Bunny',
        ),
        'Big Buck Bunny.m3u8',
      );
    });

    test('keeps a descriptive manifest file name', () {
      expect(
        streamSuggestedName(
          'https://cdn.example.com/videos/旅行日记-第一集.m3u8',
          pageTitle: '站点首页',
        ),
        '旅行日记-第一集.m3u8',
      );
    });

    test('falls back to the parent folder or host when no title is known', () {
      expect(
        streamSuggestedName('https://cdn.example.com/stream-800/index.m3u8'),
        'stream-800.m3u8',
      );
      expect(
        streamSuggestedName('https://cdn.example.com/index.m3u8'),
        'cdn.example.com.m3u8',
      );
    });

    test('keeps the dash extension and sanitizes unsafe title characters', () {
      expect(
        streamSuggestedName(
          'https://cdn.example.com/manifest.mpd',
          pageTitle: 'a/b:c*?',
        ),
        'a_b_c__.mpd',
      );
    });

    test('uses the manifest path segment to tell same-page streams apart', () {
      const title = '跨界监狱 · 第 3 集 · 黄果短剧';
      expect(
        streamSuggestedNames([
          for (final part in ['1', '2', '3'])
            StreamNamingInput(
              'https://huangguo.day/media/hg-20837/$part/index.m3u8',
              pageTitle: title,
            ),
        ]),
        ['$title - 1.m3u8', '$title - 2.m3u8', '$title - 3.m3u8'],
      );
    });

    test('falls back to numbering when the manifest paths also match', () {
      expect(
        streamSuggestedNames([
          StreamNamingInput(
            'https://cdn.example.com/hls/index.m3u8',
            pageTitle: '某部电影',
          ),
          StreamNamingInput(
            'https://cdn.example.com/hls/index.m3u8?token=2',
            pageTitle: '某部电影',
          ),
        ]),
        ['某部电影.m3u8', '某部电影 (2).m3u8'],
      );
    });

    test('falls back to the page URL when manifest paths match', () {
      expect(
        streamSuggestedNames([
          StreamNamingInput(
            'https://cdn.example.com/hls/index.m3u8',
            pageTitle: '某部电影',
            pageUrl: 'https://site.example/play/ep1',
          ),
          StreamNamingInput(
            'https://cdn.example.com/hls/index.m3u8?token=2',
            pageTitle: '某部电影',
            pageUrl: 'https://site.example/play/ep2',
          ),
        ]),
        ['某部电影 - ep1.m3u8', '某部电影 - ep2.m3u8'],
      );
    });

    test('uses the page title recorded for each stream', () {
      expect(
        streamSuggestedNames([
          StreamNamingInput(
            'https://cdn.example.com/1/index.m3u8',
            pageTitle: '第一集',
          ),
          StreamNamingInput(
            'https://cdn.example.com/2/index.m3u8',
            pageTitle: '第二集',
          ),
        ]),
        ['第一集.m3u8', '第二集.m3u8'],
      );
    });
  });

  testWidgets('openWebBrowser rejects non-HTTP links without navigating', (
    tester,
  ) async {
    final fixture = await BrowserUiFixture.create();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => openWebBrowser(
                    context,
                    fixture.services,
                    'ftp://example.com/file',
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('无法在内置浏览器打开该链接，可复制后重试'), findsOneWidget);
      expect(find.byType(WebBrowserPage), findsNothing);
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

  testWidgets('sniffs manifests and hands them to the download dialog', (
    tester,
  ) async {
    final previous = InAppWebViewPlatform.instance;
    final platform = MockWebPlatform();
    InAppWebViewPlatform.instance = platform;
    final fixture = await BrowserUiFixture.create();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: WebBrowserPage(
            fixture.services,
            initialUrl: Uri.parse('https://example.test/watch'),
          ),
        ),
      );
      await tester.pump();
      final view = platform.views.last;
      final controller = view.controllerFromPlatform<InAppWebViewController>(
        platform.controller,
      );
      view.params.onWebViewCreated!(controller);
      await tester.pump();
      view.params.onLoadStop!(controller, WebUri('https://example.test/watch'));
      await tester.pump();

      // Resource interception and the JS hook both report manifests.
      view.params.onLoadResource!(
        controller,
        LoadedResource(url: WebUri('https://cdn.example.test/v/index.m3u8')),
      );
      platform.controller.handlers['asterSniff']!([
        'https://cdn.example.test/v2/index.m3u8',
      ]);
      await tester.pump();
      // A non-manifest resource is ignored.
      view.params.onLoadResource!(
        controller,
        LoadedResource(url: WebUri('https://cdn.example.test/v/poster.jpg')),
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('web-browser-streams')));
      await tester.pumpAndSettle();
      expect(find.text('检测到的视频流'), findsOneWidget);
      expect(find.text('用文析下载'), findsNWidgets(2));
      expect(find.text('示例页面 - v.m3u8'), findsOneWidget);
      expect(find.text('示例页面 - v2.m3u8'), findsOneWidget);

      await tester.tap(find.text('用文析下载').at(1));
      await tester.pumpAndSettle();
      expect(find.text('新建下载'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('direct-download-name')))
            .controller!
            .text,
        '示例页面 - v2.m3u8',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('direct-download-url')))
            .controller!
            .text,
        contains('.m3u8'),
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('web-browser-streams')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('用文析下载').first);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('direct-download-name')))
            .controller!
            .text,
        '示例页面 - v.m3u8',
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (previous != null) InAppWebViewPlatform.instance = previous;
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

  testWidgets('names each stream with the page title it was sniffed on', (
    tester,
  ) async {
    final previous = InAppWebViewPlatform.instance;
    final platform = MockWebPlatform();
    InAppWebViewPlatform.instance = platform;
    final fixture = await BrowserUiFixture.create();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: WebBrowserPage(
            fixture.services,
            initialUrl: Uri.parse('https://site.example/ep1'),
          ),
        ),
      );
      await tester.pump();
      final view = platform.views.last;
      final controller = view.controllerFromPlatform<InAppWebViewController>(
        platform.controller,
      );
      view.params.onWebViewCreated!(controller);
      await tester.pump();

      platform.controller.title = '第一集';
      view.params.onLoadStart!(controller, WebUri('https://site.example/ep1'));
      view.params.onLoadStop!(controller, WebUri('https://site.example/ep1'));
      await tester.pump();
      view.params.onLoadResource!(
        controller,
        LoadedResource(url: WebUri('https://cdn.example.test/1/index.m3u8')),
      );
      await tester.pump();

      platform.controller.title = '第二集';
      view.params.onLoadStart!(controller, WebUri('https://site.example/ep2'));
      view.params.onLoadStop!(controller, WebUri('https://site.example/ep2'));
      await tester.pump();
      view.params.onLoadResource!(
        controller,
        LoadedResource(url: WebUri('https://cdn.example.test/2/index.m3u8')),
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('web-browser-streams')));
      await tester.pumpAndSettle();
      expect(find.text('第一集.m3u8'), findsOneWidget);
      expect(find.text('第二集.m3u8'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (previous != null) InAppWebViewPlatform.instance = previous;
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

  testWidgets('the stream button snapshots the page title at click time', (
    tester,
  ) async {
    final previous = InAppWebViewPlatform.instance;
    final platform = MockWebPlatform();
    InAppWebViewPlatform.instance = platform;
    final fixture = await BrowserUiFixture.create();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: WebBrowserPage(
            fixture.services,
            initialUrl: Uri.parse('https://example.test/watch'),
          ),
        ),
      );
      await tester.pump();
      final view = platform.views.last;
      final controller = view.controllerFromPlatform<InAppWebViewController>(
        platform.controller,
      );
      view.params.onWebViewCreated!(controller);
      await tester.pump();

      platform.controller.title = '原标题';
      view.params.onLoadStart!(
        controller,
        WebUri('https://example.test/watch'),
      );
      view.params.onLoadStop!(controller, WebUri('https://example.test/watch'));
      await tester.pump();
      view.params.onLoadResource!(
        controller,
        LoadedResource(url: WebUri('https://cdn.example.test/index.m3u8')),
      );
      await tester.pump();

      platform.controller.title = '新标题';
      view.params.onTitleChanged!(controller, '新标题');
      await tester.pump();

      await tester.tap(find.byKey(const Key('web-browser-streams')));
      await tester.pumpAndSettle();
      expect(find.text('新标题.m3u8'), findsOneWidget);
      await tester.tap(find.text('用文析下载'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('direct-download-name')))
            .controller!
            .text,
        '新标题.m3u8',
      );

      platform.controller.title = '又改了';
      view.params.onTitleChanged!(controller, '又改了');
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('direct-download-name')))
            .controller!
            .text,
        '新标题.m3u8',
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (previous != null) InAppWebViewPlatform.instance = previous;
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

  testWidgets('address bar navigates to a typed URL', (tester) async {
    final previous = InAppWebViewPlatform.instance;
    final platform = MockWebPlatform();
    InAppWebViewPlatform.instance = platform;
    final fixture = await BrowserUiFixture.create();
    try {
      await tester.pumpWidget(MaterialApp(home: WebBrowserPage(fixture.services)));
      await tester.pump();
      final view = platform.views.last;
      final controller = view.controllerFromPlatform<InAppWebViewController>(
        platform.controller,
      );
      view.params.onWebViewCreated!(controller);
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('web-browser-address')),
        'https://video.example.test/watch',
      );
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
      expect(
        platform.controller.url.toString(),
        'https://video.example.test/watch',
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (previous != null) InAppWebViewPlatform.instance = previous;
      await fixture.close();
    }
  });

  testWidgets('stream list supports multi-select download and delete', (
    tester,
  ) async {
    final previous = InAppWebViewPlatform.instance;
    final platform = MockWebPlatform();
    InAppWebViewPlatform.instance = platform;
    final fixture = await BrowserUiFixture.create();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: WebBrowserPage(
            fixture.services,
            initialUrl: Uri.parse('https://huangguo.day/play/20837'),
          ),
        ),
      );
      await tester.pump();
      final view = platform.views.last;
      final controller = view.controllerFromPlatform<InAppWebViewController>(
        platform.controller,
      );
      view.params.onWebViewCreated!(controller);
      await tester.pump();
      view.params.onLoadStop!(
        controller,
        WebUri('https://huangguo.day/play/20837'),
      );
      await tester.pump();
      for (final part in ['1', '2', '3']) {
        platform.controller.handlers['asterSniff']!([
          'https://huangguo.day/media/hg-20837/$part/index.m3u8',
        ]);
      }
      await tester.pump();

      await tester.tap(find.byKey(const Key('web-browser-streams')));
      await tester.pumpAndSettle();
      expect(find.text('示例页面 - 1.m3u8'), findsOneWidget);
      expect(find.text('示例页面 - 2.m3u8'), findsOneWidget);
      expect(find.text('示例页面 - 3.m3u8'), findsOneWidget);

      await tester.tap(find.byKey(const Key('web-browser-streams-select')));
      await tester.pump();
      expect(find.byType(Checkbox), findsNWidgets(3));
      await tester.tap(find.byType(Checkbox).at(1));
      await tester.pump();
      await tester.tap(find.byType(Checkbox).at(2));
      await tester.pump();
      expect(find.text('已选 2/3'), findsOneWidget);

      await tester.tap(find.byKey(const Key('web-browser-streams-download')));
      await tester.pumpAndSettle();
      expect(fixture.services.downloads.tasks, hasLength(2));
      expect(
        fixture.services.downloads.tasks
            .map((task) => task.spec.fileName)
            .toSet(),
        {'示例页面 - 2.m3u8', '示例页面 - 3.m3u8'},
      );
      expect(find.text('已添加 2 个下载任务'), findsOneWidget);

      await tester.tap(find.byKey(const Key('web-browser-streams')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('web-browser-streams-select')));
      await tester.pump();
      await tester.tap(find.byType(Checkbox).first);
      await tester.pump();
      await tester.tap(find.byKey(const Key('web-browser-streams-delete')));
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text('示例页面 - 2.m3u8'), findsOneWidget);
      expect(find.text('示例页面 - 3.m3u8'), findsOneWidget);
      expect(find.text('已删除 1 个视频流'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (previous != null) InAppWebViewPlatform.instance = previous;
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

  testWidgets('shell browser button opens the in-app browser', (tester) async {
    final previous = InAppWebViewPlatform.instance;
    InAppWebViewPlatform.instance = MockWebPlatform();
    final fixture = await BrowserUiFixture.create();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    try {
      tester.view.physicalSize = const Size(393, 864);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('open-web-browser')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(WebBrowserPage), findsOneWidget);
      expect(find.byKey(const Key('web-browser-address')), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (previous != null) InAppWebViewPlatform.instance = previous;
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

  testWidgets('desktop rail stays visible while the in-app browser is open', (
    tester,
  ) async {
    final previous = InAppWebViewPlatform.instance;
    InAppWebViewPlatform.instance = MockWebPlatform();
    final fixture = await BrowserUiFixture.create();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    try {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(AppNavigation), findsOneWidget);

      await tester.tap(find.byKey(const Key('open-web-browser')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(WebBrowserPage), findsOneWidget);
      // The desktop rail must not be covered by the browser route.
      expect(find.byKey(const Key('navigation-rail-surface')), findsOneWidget);
      expect(find.byKey(const ValueKey('navigation-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('navigation-3')), findsOneWidget);

      // Choosing another destination from the rail closes the browser first.
      await tester.tap(find.byKey(const ValueKey('navigation-3')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(WebBrowserPage), findsNothing);
      expect(
        tester
            .widget<AppNavigation>(find.byType(AppNavigation))
            .selectedIndex,
        3,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (previous != null) InAppWebViewPlatform.instance = previous;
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

  testWidgets('tapping the current rail tab closes the in-app browser', (
    tester,
  ) async {
    final previous = InAppWebViewPlatform.instance;
    InAppWebViewPlatform.instance = MockWebPlatform();
    final fixture = await BrowserUiFixture.create();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    try {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(AsterLinkApp(fixture.services, initialTab: 3));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byKey(const Key('open-web-browser')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(WebBrowserPage), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('navigation-3')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(WebBrowserPage), findsNothing);
      expect(
        tester.widget<AppNavigation>(find.byType(AppNavigation)).selectedIndex,
        3,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (previous != null) InAppWebViewPlatform.instance = previous;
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
