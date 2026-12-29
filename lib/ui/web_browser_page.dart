import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../app_services.dart';
import '../data/web_browser_history.dart';
import '../diagnostics/app_log.dart';
import '../domain/auth.dart' show WebLoginTarget;
import '../domain/stream_names.dart';
import 'common.dart';
import 'parse_page.dart' show directDownloadDialog;
import 'web_browser_history_page.dart';

export '../domain/stream_names.dart' show isStreamUrl, streamSuggestedName;

/// Shell-owned overlay navigator used on wide (rail) layouts so the desktop
/// left navigation stays visible while the in-app browser is open. Null on
/// narrow layouts, which push the browser on the regular navigator instead.
final GlobalKey<NavigatorState> shellBrowserNavigatorKey =
    GlobalKey<NavigatorState>();

Future<void> _pushBrowser(BuildContext context, Widget page) {
  final route = MaterialPageRoute<void>(builder: (_) => page);
  final shell = shellBrowserNavigatorKey.currentState;
  // On the rail layout the browser lives above the content area, below the
  // rail; elsewhere it covers the shell like any other full-screen page.
  return shell != null
      ? shell.push<void>(route)
      : Navigator.of(context).push<void>(route);
}

/// A playback manifest observed while browsing, with the context needed to
/// fetch its segments (referer / user agent / cookies).
class SniffedStream {
  SniffedStream({
    required this.url,
    required this.label,
    this.referer,
    this.userAgent,
  });
  final String url, label;
  final String? referer, userAgent;
}

/// Opens [url] in the in-app browser, which sniffs video manifests and offers
/// "用文析下载". Non-HTTP(S) links are rejected with a message.
Future<void> openWebBrowser(
  BuildContext context,
  AppServices services,
  String url, {
  String? title,
}) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      !uri.hasScheme ||
      !const {'http', 'https'}.contains(uri.scheme)) {
    message(context, '无法在内置浏览器打开该链接，可复制后重试');
    return;
  }
  await _pushBrowser(
    context,
    WebBrowserPage(services, initialUrl: uri, title: title),
  );
}

/// Opens the in-app browser at a blank page with the address bar focused, so
/// the user can type any URL directly (browser as a standalone entry).
Future<void> openWebBrowserHome(BuildContext context, AppServices services) {
  return _pushBrowser(context, WebBrowserPage(services));
}

class WebBrowserPage extends StatefulWidget {
  const WebBrowserPage(
    this.services, {
    super.key,
    this.initialUrl,
    this.title,
  });
  final AppServices services;
  final Uri? initialUrl;
  final String? title;

  @override
  State<WebBrowserPage> createState() => _WebBrowserPageState();
}

class _WebBrowserPageState extends State<WebBrowserPage> {
  InAppWebViewController? _web;
  final _streams = <String, SniffedStream>{};
  late String _title = widget.title?.isNotEmpty == true
      ? widget.title!
      : (widget.initialUrl?.host ?? '浏览器');
  late final _address = TextEditingController(
    text: widget.initialUrl?.toString() ?? '',
  );
  final _addressFocus = FocusNode();
  Uri? _pageUrl;
  double _progress = 0;
  bool _loading = false;
  bool _canBack = false, _canForward = false;
  String _error = '';
  late final String _userAgent = WebLoginTarget.mobileUserAgent;
  late final _history = WebBrowserHistory(widget.services.store);

  @override
  void initState() {
    super.initState();
    _loading = widget.initialUrl != null;
    if (widget.initialUrl == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _addressFocus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _address.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  Future<void> _navigate(String raw) async {
    var text = raw.trim();
    if (text.isEmpty) return;
    if (!text.contains('://')) text = 'https://$text';
    final uri = Uri.tryParse(text);
    if (uri == null ||
        !uri.hasScheme ||
        !const {'http', 'https'}.contains(uri.scheme)) {
      message(context, '请输入有效的 http/https 网址');
      return;
    }
    _addressFocus.unfocus();
    setState(() {
      _loading = true;
      _error = '';
      _address.text = uri.toString();
    });
    await _web?.loadUrl(urlRequest: URLRequest(url: WebUri(uri.toString())));
  }

  InAppWebViewSettings get _settings => InAppWebViewSettings(
    javaScriptEnabled: true,
    domStorageEnabled: true,
    useOnLoadResource: true,
    useShouldInterceptRequest: defaultTargetPlatform == TargetPlatform.android,
    supportZoom: true,
    builtInZoomControls: true,
    displayZoomControls: false,
    mixedContentMode: MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE,
    thirdPartyCookiesEnabled: true,
    incognito: false,
    cacheEnabled: true,
    userAgent: _userAgent,
    preferredContentMode: UserPreferredContentMode.MOBILE,
    mediaPlaybackRequiresUserGesture: false,
    useWideViewPort: true,
    loadWithOverviewMode: true,
  );

  // Hooks XHR/fetch and media elements so dynamically built manifest URLs are
  // reported even on platforms without request interception (iOS/macOS).
  static const _sniffScript = r'''
(function() {
  if (window.__asterSniff) return;
  window.__asterSniff = true;
  var re = /\.(m3u8|mpd)(\?|#|$)/i;
  function report(u) {
    try {
      if (typeof u === 'string' && re.test(u) && window.flutter_inappwebview) {
        window.flutter_inappwebview.callHandler('asterSniff', u);
      }
    } catch (e) {}
  }
  var open = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function(m, u) {
    report(u);
    return open.apply(this, arguments);
  };
  var fetch = window.fetch;
  if (fetch) {
    window.fetch = function(input) {
      try { report(typeof input === 'string' ? input : (input && input.url)); } catch (e) {}
      return fetch.apply(this, arguments);
    };
  }
  function scan() {
    try {
      document.querySelectorAll('video,audio,source').forEach(function(el) {
        report(el.src || el.currentSrc);
      });
    } catch (e) {}
  }
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', scan);
  } else {
    scan();
  }
  setInterval(scan, 1500);
})();
''';

  void _addStream(String url, {String? referer}) {
    if (!mounted || !isStreamUrl(url)) return;
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || _streams.containsKey(url)) return;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final label = segments.isNotEmpty && isStreamUrl(segments.last)
        ? segments.last
        : uri.host;
    setState(() {
      _streams[url] = SniffedStream(
        url: url,
        label: label,
        referer: referer ?? (_pageUrl ?? widget.initialUrl)?.toString() ?? '',
        userAgent: _userAgent,
      );
    });
  }

  Future<void> _updateNavigation() async {
    final web = _web;
    if (web == null || !mounted) return;
    final back = await web.canGoBack();
    final forward = await web.canGoForward();
    if (mounted) {
      setState(() {
        _canBack = back;
        _canForward = forward;
      });
    }
  }

  Future<void> _download(SniffedStream stream) async {
    final headers = <String, String>{
      if (stream.referer != null) 'Referer': stream.referer!,
      if (stream.userAgent != null) 'User-Agent': stream.userAgent!,
    };
    try {
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(stream.url),
      );
      if (cookies.isNotEmpty) {
        headers['Cookie'] = cookies
            .map((c) => '${c.name}=${c.value}')
            .join('; ');
      }
    } catch (_) {
      // Cookies are best-effort; many HLS sites only need referer + UA.
    }
    if (!mounted) return;
    await directDownloadDialog(
      context,
      widget.services,
      initial: stream.url,
      fileName: streamSuggestedName(stream.url, pageTitle: _title),
      headers: headers,
    );
  }

  Future<void> _showStreams() async {
    if (_streams.isEmpty) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * .7,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text(
                  '检测到的视频流',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final stream in _streams.values)
                      ListTile(
                        leading: const Icon(Icons.movie_outlined),
                        title: Text(
                          streamSuggestedName(stream.url, pageTitle: _title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          stream.url,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: FilledButton(
                          onPressed: () {
                            Navigator.pop(sheetContext);
                            unawaited(_download(stream));
                          },
                          child: const Text('用文析下载'),
                        ),
                      ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Text(
                  '加密或 blob 播放流可能无法下载；下载会带上当前页面的 Referer 与 Cookie。',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _reload() async {
    setState(() {
      _error = '';
      _loading = true;
    });
    await _web?.reload();
  }

  Future<void> _rememberVisit(Uri? uri, String title) async {
    if (uri == null) return;
    try {
      await _history.record(uri, title: title);
    } catch (error, stack) {
      DiagnosticLog.error('web_browser.history_save_failed', error, stack);
    }
  }

  Future<void> _openHistory() async {
    final url = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => WebBrowserHistoryPage(_history)),
    );
    if (url == null || !mounted) return;
    await _navigate(url);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '关闭',
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Text(_title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '后退',
            onPressed: _canBack ? () => unawaited(_web?.goBack()) : null,
            icon: const Icon(Icons.arrow_back),
          ),
          IconButton(
            tooltip: '前进',
            onPressed: _canForward ? () => unawaited(_web?.goForward()) : null,
            icon: const Icon(Icons.arrow_forward),
          ),
          IconButton(
            key: const Key('web-browser-streams'),
            tooltip: '检测到的视频流',
            onPressed: _streams.isEmpty ? null : _showStreams,
            icon: Badge.count(
              count: _streams.length,
              isLabelVisible: _streams.isNotEmpty,
              child: const Icon(Icons.video_library_outlined),
            ),
          ),
          IconButton(
            tooltip: '重新加载',
            onPressed: _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('web-browser-address'),
                    controller: _address,
                    focusNode: _addressFocus,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.go,
                    autocorrect: false,
                    enableSuggestions: false,
                    style: const TextStyle(fontSize: 14),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: '输入网址，回车打开',
                      prefixIcon: const Icon(Icons.public, size: 18),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                    ),
                    onSubmitted: _navigate,
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  key: const Key('web-browser-history'),
                  tooltip: '浏览历史',
                  onPressed: _openHistory,
                  icon: const Icon(Icons.history),
                ),
                IconButton(
                  tooltip: '打开',
                  onPressed: () => unawaited(_navigate(_address.text)),
                  icon: const Icon(Icons.arrow_forward_rounded),
                ),
              ],
            ),
          ),
        ),
      ),
      body: Column(
        children: [
          if (_loading && _progress < 1)
            LinearProgressIndicator(value: _progress == 0 ? null : _progress),
          if (_error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text(_error, style: TextStyle(color: colors.error)),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _reload,
                    icon: const Icon(Icons.refresh),
                    label: const Text('重新加载'),
                  ),
                ],
              ),
            ),
          Expanded(
            child: InAppWebView(
              key: const ValueKey('web-browser-view'),
              initialUrlRequest: URLRequest(
                url: WebUri(widget.initialUrl?.toString() ?? 'about:blank'),
              ),
              initialSettings: _settings,
              initialUserScripts: UnmodifiableListView([
                UserScript(
                  source: _sniffScript,
                  injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                  forMainFrameOnly: false,
                ),
              ]),
              onWebViewCreated: (web) {
                _web = web;
                web.addJavaScriptHandler(
                  handlerName: 'asterSniff',
                  callback: (args) {
                    if (args.isNotEmpty) {
                      _addStream(args.first.toString());
                    }
                  },
                );
              },
              onLoadStart: (web, uri) {
                if (!mounted) return;
                setState(() {
                  _loading = true;
                  _error = '';
                  _pageUrl = uri;
                });
                if (uri != null && uri.toString() != 'about:blank') {
                  _address.text = uri.toString();
                }
              },
              onLoadStop: (web, uri) async {
                if (!mounted) return;
                setState(() {
                  _loading = false;
                  _progress = 1;
                  _pageUrl = uri ?? _pageUrl;
                });
                final title = await web.getTitle();
                if (mounted && title != null && title.isNotEmpty) {
                  setState(() => _title = title);
                }
                if (mounted) {
                  await _rememberVisit(
                    uri,
                    title != null && title.isNotEmpty ? title : _title,
                  );
                }
                await _updateNavigation();
              },
              onTitleChanged: (web, title) {
                if (mounted && title != null && title.isNotEmpty) {
                  setState(() => _title = title);
                }
              },
              onProgressChanged: (web, value) {
                if (mounted) setState(() => _progress = value / 100);
              },
              onLoadResource: (web, resource) {
                final url = resource.url?.toString();
                if (url != null) _addStream(url);
              },
              shouldInterceptRequest: (web, request) async {
                _addStream(request.url.toString());
                return null;
              },
              onDownloadStartRequest: (web, request) async {
                final url = request.url.toString();
                final uri = Uri.tryParse(url);
                if (uri == null ||
                    !const {'http', 'https'}.contains(uri.scheme)) {
                  return;
                }
                if (!mounted) return;
                await directDownloadDialog(
                  context,
                  widget.services,
                  initial: url,
                  fileName: request.suggestedFilename ?? '',
                  headers: {
                    'Referer': (_pageUrl ?? widget.initialUrl)?.toString() ?? '',
                    'User-Agent': _userAgent,
                  },
                );
              },
              shouldOverrideUrlLoading: (web, action) async {
                final uri = action.request.url;
                final scheme = uri?.scheme.toLowerCase() ?? '';
                return const {'http', 'https', 'about'}.contains(scheme)
                    ? NavigationActionPolicy.ALLOW
                    : NavigationActionPolicy.CANCEL;
              },
              onReceivedError: (web, request, error) {
                if (!mounted || request.isForMainFrame != true) return;
                setState(() {
                  _loading = false;
                  _error = '页面加载失败（${error.type}），请检查网络后重新加载';
                });
              },
            ),
          ),
        ],
      ),
    );
  }
}
