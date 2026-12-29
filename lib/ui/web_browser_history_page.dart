import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../core/json.dart';
import '../data/web_browser_history.dart';
import 'common.dart';

/// Lists pages opened in the in-app browser. Tapping an entry returns its URL
/// to the caller; deleting an entry or clearing the list updates the local
/// store immediately.
class WebBrowserHistoryPage extends StatefulWidget {
  const WebBrowserHistoryPage(this.history, {super.key});
  final WebBrowserHistory history;

  @override
  State<WebBrowserHistoryPage> createState() => _WebBrowserHistoryPageState();
}

class _WebBrowserHistoryPageState extends State<WebBrowserHistoryPage> {
  late var _entries = widget.history.entries;

  void _refresh() => setState(() => _entries = widget.history.entries);

  Future<void> _remove(WebBrowserHistoryEntry entry) async {
    try {
      await widget.history.remove(entry.url);
      if (mounted) _refresh();
    } catch (error) {
      if (mounted) message(context, errorText(error));
    }
  }

  Future<void> _clear() async {
    if (!await confirm(
          context,
          '清空浏览历史',
          '清空全部浏览记录？此操作不会影响下载任务或网页登录状态。',
          action: '清空',
          destructive: true,
        ) ||
        !mounted) {
      return;
    }
    try {
      await widget.history.clear();
      if (mounted) _refresh();
    } catch (error) {
      if (mounted) message(context, errorText(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    return PageFrame(
      key: const Key('web-browser-history-page'),
      title: '浏览历史',
      actions: [
        if (entries.isNotEmpty)
          TextButton(
            key: const Key('web-browser-history-clear'),
            onPressed: _clear,
            child: const Text('清空'),
          ),
      ],
      child: entries.isEmpty
          ? const EmptyPanel(
              '暂无浏览历史',
              '在内置浏览器打开过的网页会保存在这里',
              icon: CupertinoIcons.clock,
            )
          : ListView.separated(
              key: const Key('web-browser-history-list'),
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: entries.length,
              separatorBuilder: (_, _) => Divider(
                height: 1,
                indent: 20,
                endIndent: 20,
                color: border(context),
              ),
              itemBuilder: (context, index) {
                final entry = entries[index];
                final title = entry.title.ifEmpty(entry.url);
                return ListTile(
                  key: ValueKey('web-browser-history-${entry.url}'),
                  leading: Icon(
                    CupertinoIcons.clock,
                    size: 20,
                    color: secondary(context),
                  ),
                  title: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (title != entry.url)
                        Text(
                          entry.url,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: secondary(context),
                          ),
                        ),
                      Text(
                        formatDate(entry.visitedAt.millisecondsSinceEpoch),
                        style: TextStyle(
                          fontSize: 11,
                          color: secondary(context),
                        ),
                      ),
                    ],
                  ),
                  onTap: () => Navigator.pop(context, entry.url),
                  trailing: IconButton(
                    key: ValueKey('web-browser-history-remove-${entry.url}'),
                    tooltip: '删除这条历史',
                    icon: const Icon(CupertinoIcons.xmark, size: 16),
                    onPressed: () => _remove(entry),
                  ),
                );
              },
            ),
    );
  }
}
