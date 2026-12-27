import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// A minimal in-app WebView platform for widget tests: renders a placeholder,
/// records JavaScript handlers, and exposes the widget callbacks so tests can
/// drive navigation/resource events without a real browser engine.
class MockWebController extends PlatformInAppWebViewController {
  MockWebController()
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 91),
      );
  WebUri url = WebUri('about:blank');
  String title = '示例页面';
  final handlers = <String, JavaScriptHandlerCallback>{};
  int reloads = 0;

  @override
  Future<WebUri?> getUrl() async => url;
  @override
  Future<String?> getTitle() async => title;
  @override
  Future<bool> canGoBack() async => false;
  @override
  Future<bool> canGoForward() async => false;
  @override
  Future<void> reload() async {
    reloads++;
  }

  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async {
    url = urlRequest.url ?? url;
  }

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required JavaScriptHandlerCallback callback,
  }) {
    handlers[handlerName] = callback;
  }

  @override
  JavaScriptHandlerCallback? removeJavaScriptHandler({
    required String handlerName,
  }) => handlers.remove(handlerName);
}

class MockWebView extends PlatformInAppWebViewWidget {
  MockWebView(super.params) : super.implementation();
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      params.controllerFromPlatform!(controller) as T;
  @override
  void dispose() {}
}

class MockWebPlatform extends InAppWebViewPlatform {
  final views = <MockWebView>[];
  final controller = MockWebController();
  @override
  PlatformInAppWebViewController createPlatformInAppWebViewController(
    PlatformInAppWebViewControllerCreationParams params,
  ) => controller;
  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) {
    final view = MockWebView(params);
    views.add(view);
    return view;
  }
}
