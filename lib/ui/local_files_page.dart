import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../app_services.dart';
import '../core/json.dart';
import '../platform/completed_file_actions.dart';
import '../playback/playback_sources.dart';
import '../preview/document_format.dart';
import 'app_popup_menu.dart';
import 'common.dart';
import 'document_preview.dart';
import 'player_page.dart';

class _LocalFile {
  const _LocalFile({
    required this.path,
    required this.name,
    required this.isDirectory,
    required this.size,
  });

  final String path, name;
  final bool isDirectory;
  final int size;
}

/// The bottom "文件" tab: a plain directory browser rooted at the app-managed
/// download directory (iOS `Documents/Downloads`, macOS `~/Downloads/AsterLink`).
///
/// It intentionally does not browse arbitrary disks or Files providers. Other
/// screens can open a directory inside the root through
/// `services.requestLocalFiles(path)`; out-of-root targets are shown with their
/// parent as a temporary root so "查看文件" after extracting to a custom
/// download location still works.
class LocalFilesPage extends StatefulWidget {
  const LocalFilesPage(this.services, {super.key, this.active = true});

  final AppServices services;
  final bool active;

  @override
  State<LocalFilesPage> createState() => _LocalFilesPageState();
}

class _LocalFilesPageState extends State<LocalFilesPage> {
  final _actions = CompletedFileActions();
  String? _root, _current;
  List<_LocalFile>? _entries;
  String? _error;
  bool _loading = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.services.localFilesNavigation.addListener(_onNavigationRequest);
    _root = widget.services.files.localFilesRoot;
    _current = _root;
    final target = widget.services.localFilesTarget;
    if (target != null) {
      widget.services.localFilesTarget = null;
      _setTarget(target);
    }
    unawaited(_load());
  }

  @override
  void didUpdateWidget(LocalFilesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) unawaited(_load());
  }

  @override
  void dispose() {
    widget.services.localFilesNavigation.removeListener(_onNavigationRequest);
    super.dispose();
  }

  void _onNavigationRequest() {
    if (!mounted) return;
    final target = widget.services.localFilesTarget;
    if (target == null) return;
    widget.services.localFilesTarget = null;
    setState(() {
      _setTarget(target);
      _entries = null;
    });
    unawaited(_load());
  }

  void _setTarget(String target) {
    final base = widget.services.files.localFilesRoot;
    _root = base != null && (p.equals(base, target) || p.isWithin(base, target))
        ? base
        : p.dirname(target);
    _current = target;
  }

  Future<void> _load() async {
    final current = _current;
    final generation = ++_generation;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    if (current == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '当前平台没有可浏览的本地文件';
          _entries = const [];
        });
      }
      return;
    }
    try {
      final directory = Directory(current);
      if (!await directory.exists()) {
        throw const AppException('文件夹不存在或已被移动');
      }
      final entities = await directory.list(followLinks: false).toList();
      final entries = <_LocalFile>[];
      for (final entity in entities) {
        final name = p.basename(entity.path);
        if (name.isEmpty || name.startsWith('.') || entity is Link) continue;
        if (entity is Directory) {
          entries.add(
            _LocalFile(
              path: entity.path,
              name: name,
              isDirectory: true,
              size: 0,
            ),
          );
        } else if (entity is File) {
          var size = 0;
          try {
            size = (await entity.stat()).size;
          } catch (_) {
            // A file can disappear while the directory is being listed.
          }
          entries.add(
            _LocalFile(
              path: entity.path,
              name: name,
              isDirectory: false,
              size: size,
            ),
          );
        }
      }
      entries.sort((a, b) {
        if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      if (!mounted || generation != _generation) return;
      setState(() {
        _entries = entries;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _entries = const [];
        _loading = false;
        _error = errorText(error);
      });
    }
  }

  void _openDirectory(String path) {
    setState(() {
      _current = path;
      _entries = null;
    });
    unawaited(_load());
  }

  void _goUp() {
    final current = _current;
    final root = _root;
    if (current == null || root == null || p.equals(current, root)) return;
    final parent = p.dirname(current);
    _openDirectory(
      p.equals(parent, root) || p.isWithin(root, parent) ? parent : root,
    );
  }

  void _resetToRoot() {
    final root = widget.services.files.localFilesRoot;
    if (root == null) return;
    setState(() {
      _root = root;
      _current = root;
      _entries = null;
    });
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      key: const PageStorageKey('local-files-page'),
      children: [
        _buildToolbar(colors),
        Divider(height: 1, color: border(context)),
        Expanded(child: _buildBody(colors)),
      ],
    );
  }

  Widget _buildToolbar(ColorScheme colors) {
    final root = _root, current = _current;
    final crumbs = <(String, String)>[];
    if (root != null && current != null) {
      crumbs.add((p.basename(root).isEmpty ? root : p.basename(root), root));
      if (!p.equals(root, current)) {
        var path = root;
        for (final part in p.split(p.relative(current, from: root))) {
          path = p.join(path, part);
          crumbs.add((part, path));
        }
      }
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 2),
      child: Row(
        children: [
          if (root != null && current != null && !p.equals(root, current))
            IconButton(
              key: const Key('local-files-up'),
              tooltip: '上一级',
              onPressed: _goUp,
              icon: const Icon(CupertinoIcons.chevron_left),
            )
          else
            const SizedBox(width: 12),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < crumbs.length; i++) ...[
                    if (i > 0)
                      Text(
                        ' / ',
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    TextButton(
                      key: ValueKey('local-files-crumb-$i'),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 8,
                        ),
                        minimumSize: const Size(0, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: crumbs[i].$2 == current
                          ? null
                          : () => _openDirectory(crumbs[i].$2),
                      child: Text(
                        crumbs[i].$1,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          IconButton(
            key: const Key('local-files-refresh'),
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(CupertinoIcons.arrow_clockwise),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(ColorScheme colors) {
    final entries = _entries;
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                CupertinoIcons.folder_badge_plus,
                size: 40,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 14),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  TextButton(onPressed: _load, child: const Text('重试')),
                  if (_root != null &&
                      _root != widget.services.files.localFilesRoot)
                    TextButton(
                      onPressed: _resetToRoot,
                      child: const Text('回到下载目录'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (entries == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (entries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '还没有本地文件\n下载或解压的文件会出现在这里',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.onSurfaceVariant),
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        key: const Key('local-files-list'),
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: entries.length,
        itemBuilder: (context, index) => _buildRow(entries[index], colors),
      ),
    );
  }

  Widget _buildRow(_LocalFile entry, ColorScheme colors) {
    return InkWell(
      key: ValueKey('local-file-${entry.name}'),
      onTap: () => _activate(entry),
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: border(context), width: .5)),
        ),
        child: Row(
          children: [
            FileGlyph(entry.name, directory: entry.isDirectory, size: 30),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    entry.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14),
                  ),
                  Text(
                    entry.isDirectory ? '文件夹' : formatBytes(entry.size),
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (entry.isDirectory)
              const Padding(
                padding: EdgeInsets.only(right: 10),
                child: Icon(CupertinoIcons.chevron_right, size: 18),
              )
            else
              AppPopupMenuButton<String>(
                key: ValueKey('local-file-menu-${entry.name}'),
                tooltip: '文件操作',
                icon: CupertinoIcons.ellipsis,
                actions: const [
                  AppMenuAction(
                    value: 'open-with',
                    label: '用其他应用打开',
                    icon: CupertinoIcons.arrow_up_right_square,
                  ),
                  AppMenuAction(
                    value: 'share',
                    label: '分享文件',
                    icon: CupertinoIcons.share,
                  ),
                ],
                onSelected: (action) => _fileAction(entry, action),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _activate(_LocalFile entry) async {
    if (entry.isDirectory) {
      _openDirectory(entry.path);
      return;
    }
    await _openFile(entry);
  }

  Future<void> _openFile(_LocalFile entry) async {
    final name = entry.name;
    if (documentFormat(name) != null) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => LocalDocumentPreviewPage(
            services: widget.services,
            path: entry.path,
            name: name,
          ),
        ),
      );
      return;
    }
    final kind = fileKind(name);
    if (kind == FileKind.image) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _LocalImagePage(path: entry.path, name: name),
        ),
      );
      return;
    }
    if (kind == FileKind.video || kind == FileKind.audio) {
      final controller = localFilePlayback(
        widget.services,
        entry.path,
        name,
        size: entry.size,
      );
      try {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => PlayerPage(
              controller,
              subtitleDirectory: Directory(
                '${widget.services.cacheDirectory.path}/playback-subtitles',
              ),
            ),
          ),
        );
      } finally {
        widget.services.finishPlaybackInBackground(controller.close());
      }
      return;
    }
    await _fileAction(entry, 'open-with');
  }

  Future<void> _fileAction(_LocalFile entry, String action) async {
    try {
      if (action == 'share') {
        final box = context.findRenderObject() as RenderBox?;
        final origin = box != null && box.hasSize && !box.size.isEmpty
            ? box.localToGlobal(Offset.zero) & box.size
            : null;
        await _actions.share(entry.path, entry.name, origin: origin);
      } else {
        await _actions.openWith(entry.path, entry.name);
      }
    } catch (error) {
      if (mounted) message(context, errorText(error));
    }
  }
}

class _LocalImagePage extends StatelessWidget {
  const _LocalImagePage({required this.path, required this.name});

  final String path, name;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(name)),
    body: Center(
      child: InteractiveViewer(
        maxScale: 6,
        child: Image.file(
          File(path),
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => const Text('无法显示这张图片'),
        ),
      ),
    ),
  );
}
