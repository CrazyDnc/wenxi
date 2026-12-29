import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/data/web_browser_history.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Browser history records web pages, deduplicates and persists',
    () async {
      final store = StateStore.memory();
      addTearDown(store.dispose);
      final history = WebBrowserHistory(store);
      await history.record(
        Uri.parse('https://example.test/watch?id=1'),
        title: '第一页',
        visitedAt: DateTime(2026, 10, 1, 9),
      );
      await history.record(
        Uri.parse('https://example.test/two'),
        title: '第二页',
        visitedAt: DateTime(2026, 10, 1, 10),
      );
      await history.record(
        Uri.parse('https://example.test/watch?id=1'),
        title: '更新后的标题',
        visitedAt: DateTime(2026, 10, 1, 11),
      );
      await history.record(Uri.parse('about:blank'), title: '空白');
      await history.record(Uri.parse('file:///tmp/a.mp4'), title: '本地文件');
      await history.record(
        Uri.parse('https://example.test/no-title'),
        visitedAt: DateTime(2026, 10, 1, 12),
      );
      final reopened = WebBrowserHistory(store);
      expect(reopened.entries.map((entry) => entry.url), [
        'https://example.test/no-title',
        'https://example.test/watch?id=1',
        'https://example.test/two',
      ]);
      expect(reopened.entries[1].title, '更新后的标题');
      expect(reopened.entries[1].visitedAt, DateTime(2026, 10, 1, 11));
      expect(reopened.entries[0].title, '');
    },
  );

  test('Browser history removes one entry, clears and caps its size', () async {
    final store = StateStore.memory();
    addTearDown(store.dispose);
    final history = WebBrowserHistory(store);
    await Future.wait([
      for (var i = 0; i < 230; i++)
        history.record(
          Uri.parse('https://example.test/page/$i'),
          title: '页面 $i',
        ),
    ]);
    expect(history.entries, hasLength(WebBrowserHistory.limit));
    expect(history.entries.first.url, 'https://example.test/page/229');
    await history.remove('https://example.test/page/229');
    expect(
      history.entries.map((entry) => entry.url),
      isNot(contains('https://example.test/page/229')),
    );
    expect(history.entries, hasLength(WebBrowserHistory.limit - 1));
    await history.clear();
    expect(history.entries, isEmpty);
    expect(history.entries, WebBrowserHistory(store).entries);
  });

  test('Malformed stored browser history is ignored and can recover', () async {
    final store = StateStore.memory();
    addTearDown(store.dispose);
    final history = WebBrowserHistory(store);
    await history.record(Uri.parse('https://example.test/ok'), title: '正常记录');
    await store.change((draft) {
      draft[WebBrowserHistory.storageKey] = [
        {'url': 'javascript:alert(1)', 'visitedAt': 1},
        {'url': 'https://example.test/bad-time', 'visitedAt': 'x'},
        {'url': 'https://example.test', 'title': 42, 'visitedAt': 1},
      ];
    });
    final restored = WebBrowserHistory(store);
    expect(restored.entries.single.url, 'https://example.test');
    expect(restored.entries.single.title, '');
    await restored.record(
      Uri.parse('https://example.test/next'),
      title: '恢复记录',
    );
    expect(restored.entries.map((entry) => entry.url), [
      'https://example.test/next',
      'https://example.test',
    ]);
  });
}
