import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/data/web_browser_history.dart';
import 'package:asterlink/ui/web_browser_page.dart';

import 'browser_test_support.dart';
import 'webview_mock_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Browser history lists visits, reopens and deletes entries', (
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
            initialUrl: Uri.parse('https://example.test/one'),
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
      platform.controller.title = '第一页';
      view.params.onLoadStop!(controller, WebUri('https://example.test/one'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      platform.controller.url = WebUri('https://example.test/two');
      platform.controller.title = '第二页';
      view.params.onLoadStop!(controller, WebUri('https://example.test/two'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      final history = WebBrowserHistory(fixture.services.store);
      expect(history.entries.map((entry) => entry.title), ['第二页', '第一页']);

      await tester.tap(find.byKey(const Key('web-browser-history')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('web-browser-history-page')), findsOneWidget);
      expect(find.text('浏览历史'), findsOneWidget);
      expect(find.text('第一页'), findsOneWidget);
      expect(find.text('第二页'), findsOneWidget);

      await tester.tap(
        find.byKey(
          const ValueKey('web-browser-history-remove-https://example.test/two'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('第二页'), findsNothing);
      expect(history.entries.map((entry) => entry.title), ['第一页']);

      await tester.tap(
        find.byKey(
          const ValueKey('web-browser-history-https://example.test/one'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(WebBrowserPage), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('web-browser-address')))
            .controller!
            .text,
        'https://example.test/one',
      );
      expect(platform.controller.url.toString(), 'https://example.test/one');

      await tester.tap(find.byKey(const Key('web-browser-history')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('web-browser-history-clear')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(TextButton, '清空'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无浏览历史'), findsOneWidget);
      expect(history.entries, isEmpty);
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
