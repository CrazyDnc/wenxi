import '../core/json.dart';
import 'state_store.dart';

/// One page opened in the in-app browser. Kept in the app's private local
/// store so history survives restarts without leaving the device.
class WebBrowserHistoryEntry {
  const WebBrowserHistoryEntry({
    required this.url,
    required this.title,
    required this.visitedAt,
  });

  final String url;
  final String title;
  final DateTime visitedAt;

  Map<String, Object?> toJson() => {
    'url': url,
    'title': title,
    'visitedAt': visitedAt.millisecondsSinceEpoch,
  };
}

class WebBrowserHistory {
  const WebBrowserHistory(this.store);
  final StateStore store;

  static const limit = 200;
  static const storageKey = 'webBrowserHistory';

  static bool _isWebUrl(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        const {'http', 'https'}.contains(uri.scheme) &&
        uri.host.isNotEmpty;
  }

  List<WebBrowserHistoryEntry> _read(Json data) {
    final raw = data[storageKey];
    if (raw is! List) return const [];
    final entries = <WebBrowserHistoryEntry>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final url = item['url'], title = item['title'], stamp = item['visitedAt'];
      if (url is! String || !_isWebUrl(url)) continue;
      if (stamp is! num) continue;
      entries.add(
        WebBrowserHistoryEntry(
          url: url,
          title: title is String ? title : '',
          visitedAt: DateTime.fromMillisecondsSinceEpoch(stamp.toInt()),
        ),
      );
      if (entries.length >= limit) break;
    }
    return entries;
  }

  List<WebBrowserHistoryEntry> get entries => _read(store.data);

  Future<void> record(Uri uri, {String title = '', DateTime? visitedAt}) async {
    if (!const {'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty) {
      return;
    }
    final url = uri.toString();
    if (url.length > 4096) return;
    var cleanTitle = title.trim();
    if (cleanTitle.length > 300) cleanTitle = cleanTitle.substring(0, 300);
    final at = visitedAt ?? DateTime.now();
    await store.change((draft) {
      final previous = _read(draft);
      String? oldTitle;
      for (final entry in previous) {
        if (entry.url == url) {
          oldTitle = entry.title;
          break;
        }
      }
      final next = <WebBrowserHistoryEntry>[
        WebBrowserHistoryEntry(
          url: url,
          title: cleanTitle.isEmpty ? oldTitle ?? '' : cleanTitle,
          visitedAt: at,
        ),
        ...previous.where((entry) => entry.url != url),
      ];
      draft[storageKey] = [
        for (final entry in next.take(limit)) entry.toJson(),
      ];
    });
  }

  Future<void> remove(String url) => store.change((draft) {
    draft[storageKey] = [
      for (final entry in _read(draft))
        if (entry.url != url) entry.toJson(),
    ];
  });

  Future<void> clear() => store.change((draft) => draft.remove(storageKey));
}
