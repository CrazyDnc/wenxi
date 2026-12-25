import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../app_services.dart';
import '../archive/archive_compressor.dart';
import '../archive/archive_errors.dart';
import '../archive/archive_extractor.dart';
import '../archive/archive_format.dart';
import '../archive/archive_preview.dart';
import '../core/json.dart';
import '../data/local_file_operations.dart';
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

enum _ArchiveJobKind { extract, compress }

class _ArchiveJob {
  _ArchiveJob({required this.kind, required this.name});

  final _ArchiveJobKind kind;
  final String name;
  int filesDone = 0;
  int filesTotal = 0;
  int bytesDone = 0;
  int bytesTotal = 0;
  String currentName = '';
  VoidCallback? cancel;

  String get actionLabel => kind == _ArchiveJobKind.extract ? '解压' : '压缩';

  double? get fraction {
    if (bytesTotal > 0) {
      return (bytesDone / bytesTotal).clamp(0.0, 1.0).toDouble();
    }
    if (filesTotal > 0) {
      return (filesDone / filesTotal).clamp(0.0, 1.0).toDouble();
    }
    return null;
  }

  String get progressLabel {
    if (filesTotal == 0 && bytesTotal == 0) return '正在准备$actionLabel…';
    return '正在$actionLabel $filesDone/$filesTotal · '
        '${formatBytes(bytesDone)} / ${formatBytes(bytesTotal)}';
  }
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
  bool _selectionMode = false;
  final _selectedPaths = <String>{};
  _ArchiveJob? _archiveJob;

  LocalFileOperations? get _operations {
    final root = _root;
    return root == null ? null : LocalFileOperations(root);
  }

  @override
  void initState() {
    super.initState();
    widget.services.localFilesSelection.value = false;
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
    if (!widget.active && oldWidget.active && _selectionMode) {
      _selectionMode = false;
      _selectedPaths.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _syncSelection();
        } else if (widget.services.localFilesSelection.value) {
          widget.services.localFilesSelection.value = false;
        }
      });
    }
  }

  @override
  void dispose() {
    _archiveJob?.cancel?.call();
    widget.services.localFilesNavigation.removeListener(_onNavigationRequest);
    if (widget.services.localFilesSelection.value) {
      widget.services.localFilesSelection.value = false;
    }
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
        final present = entries.map((entry) => entry.path).toSet();
        _selectedPaths.removeWhere((path) => !present.contains(path));
        if (_selectedPaths.isEmpty) _selectionMode = false;
      });
      _syncSelection();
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
      _selectionMode = false;
      _selectedPaths.clear();
    });
    _syncSelection();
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
    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) _exitSelection();
      },
      child: Column(
        key: const PageStorageKey('local-files-page'),
        children: [
          if (_selectionMode)
            _buildSelectionHeader(colors)
          else
            _buildToolbar(colors),
          Divider(height: 1, color: border(context)),
          Expanded(child: _buildBody(colors)),
          if (_archiveJob != null) _buildArchiveProgress(colors),
          if (_selectionMode) _buildSelectionBar(colors),
        ],
      ),
    );
  }

  Widget _buildArchiveProgress(ColorScheme colors) {
    final job = _archiveJob;
    if (job == null) return const SizedBox.shrink();
    return DecoratedBox(
      key: const Key('local-files-archive-progress'),
      decoration: BoxDecoration(
        color: backgroundSurface(context),
        border: Border(top: BorderSide(color: border(context), width: .5)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(
                      key: const Key('local-files-archive-progress-bar'),
                      value: job.fraction,
                      minHeight: 4,
                    ),
                    const SizedBox(height: 7),
                    Text(
                      job.progressLabel,
                      key: const Key('local-files-archive-progress-text'),
                      style: const TextStyle(fontSize: 12),
                    ),
                    if (job.currentName.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        job.currentName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                key: const Key('local-files-archive-cancel'),
                tooltip: '取消${job.actionLabel}',
                onPressed: job.cancel,
                icon: const Icon(CupertinoIcons.xmark),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectionHeader(ColorScheme colors) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 2, 8, 2),
    child: Row(
      children: [
        IconButton(
          key: const Key('local-files-selection-close'),
          tooltip: '取消选择',
          onPressed: _exitSelection,
          icon: const Icon(CupertinoIcons.xmark),
        ),
        Expanded(
          child: Text(
            '已选 ${_selectedPaths.length} 项',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        TextButton(
          key: const Key('local-files-select-all'),
          onPressed: () {
            final entries = _entries;
            if (entries == null) return;
            setState(() {
              _selectedPaths.addAll(entries.map((entry) => entry.path));
            });
          },
          child: const Text('全选'),
        ),
      ],
    ),
  );

  Widget _buildSelectionBar(ColorScheme colors) => DecoratedBox(
    decoration: BoxDecoration(
      color: backgroundSurface(context),
      border: Border(top: BorderSide(color: border(context), width: .5)),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 4,
          runSpacing: 4,
          children: [
            TextButton.icon(
              key: const Key('local-files-move-selected'),
              onPressed: _selectedPaths.isEmpty ? null : _moveSelected,
              icon: const Icon(CupertinoIcons.folder, size: 18),
              label: const Text('移动'),
            ),
            TextButton.icon(
              key: const Key('local-files-copy-selected'),
              onPressed: _selectedPaths.isEmpty ? null : _copySelected,
              icon: const Icon(CupertinoIcons.doc_on_doc, size: 18),
              label: const Text('复制'),
            ),
            TextButton.icon(
              key: const Key('local-files-rename-selected'),
              onPressed: _selectedPaths.isEmpty ? null : _renameSelected,
              icon: const Icon(CupertinoIcons.pencil, size: 18),
              label: const Text('重命名'),
            ),
            FilledButton.icon(
              key: const Key('local-files-delete-selected'),
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: _selectedPaths.isEmpty ? null : _deleteSelected,
              icon: const Icon(CupertinoIcons.trash, size: 18),
              label: Text('删除 (${_selectedPaths.length})'),
            ),
          ],
        ),
      ),
    ),
  );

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
          AppPopupMenuButton<String>(
            key: const Key('local-files-add'),
            tooltip: '新建或导入',
            icon: CupertinoIcons.add,
            actions: const [
              AppMenuAction(
                value: 'new-folder',
                label: '新建文件夹',
                icon: CupertinoIcons.folder_badge_plus,
              ),
              AppMenuAction(
                value: 'import',
                label: '导入文件',
                icon: CupertinoIcons.arrow_down_doc,
              ),
            ],
            onSelected: (action) => action == 'new-folder'
                ? unawaited(_newFolder())
                : unawaited(_importFile()),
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
    final selected = _selectedPaths.contains(entry.path);
    final canExtract = !entry.isDirectory && isSupportedArchiveName(entry.name);
    return InkWell(
      key: ValueKey('local-file-${entry.name}'),
      onTap: () =>
          _selectionMode ? _toggleSelected(entry.path) : _activate(entry),
      onDoubleTap: !_selectionMode && !entry.isDirectory
          ? () => unawaited(_doubleTapFile(entry))
          : null,
      onLongPress: () {
        if (_selectionMode) return;
        setState(() {
          _selectionMode = true;
          _selectedPaths.add(entry.path);
        });
        _syncSelection();
      },
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: border(context), width: .5)),
        ),
        child: Row(
          children: [
            if (_selectionMode)
              Checkbox(
                value: selected,
                onChanged: (_) => _toggleSelected(entry.path),
              ),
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
            if (!_selectionMode)
              AppPopupMenuButton<String>(
                key: ValueKey('local-file-menu-${entry.name}'),
                tooltip: '文件操作',
                icon: CupertinoIcons.ellipsis,
                actions: [
                  if (canExtract)
                    const AppMenuAction(
                      value: 'extract',
                      label: '解压',
                      icon: CupertinoIcons.archivebox,
                    ),
                  if (!entry.isDirectory)
                    const AppMenuAction(
                      value: 'share',
                      label: '分享文件',
                      icon: CupertinoIcons.share,
                    ),
                  const AppMenuAction(
                    value: 'compress',
                    label: '压缩',
                    icon: CupertinoIcons.archivebox,
                  ),
                  const AppMenuAction(
                    value: 'rename',
                    label: '重命名',
                    icon: CupertinoIcons.pencil,
                  ),
                  const AppMenuAction(
                    value: 'move',
                    label: '移动到…',
                    icon: CupertinoIcons.folder,
                  ),
                  const AppMenuAction(
                    value: 'delete',
                    label: '删除',
                    icon: CupertinoIcons.trash,
                    destructive: true,
                  ),
                ],
                onSelected: (action) => _entryAction(entry, action),
              ),
          ],
        ),
      ),
    );
  }

  void _toggleSelected(String path) {
    setState(() {
      _selectionMode = true;
      if (!_selectedPaths.add(path)) _selectedPaths.remove(path);
      if (_selectedPaths.isEmpty) _selectionMode = false;
    });
    _syncSelection();
  }

  void _syncSelection() {
    final selecting = _selectionMode && _selectedPaths.isNotEmpty;
    if (widget.services.localFilesSelection.value != selecting) {
      widget.services.localFilesSelection.value = selecting;
    }
  }

  void _exitSelection() {
    setState(() {
      _selectionMode = false;
      _selectedPaths.clear();
    });
    _syncSelection();
  }

  Future<void> _entryAction(_LocalFile entry, String action) async {
    switch (action) {
      case 'extract':
        await _extract(entry);
      case 'compress':
        await _compress(entry);
      case 'share':
        await _share(entry);
      case 'rename':
        await _rename(entry);
      case 'move':
        await _move(entry);
      case 'delete':
        await _deleteEntries([entry]);
    }
  }

  Future<void> _extract(_LocalFile entry) async {
    final active = _archiveJob;
    if (active != null) {
      message(context, '正在${active.actionLabel} ${active.name}，请稍候');
      return;
    }
    final job = _ArchiveJob(kind: _ArchiveJobKind.extract, name: entry.name);
    setState(() => _archiveJob = job);
    final parent = p.dirname(entry.path);
    try {
      final preview = await inspectArchive(entry.path);
      if (!mounted || _archiveJob != job) return;
      setState(() {
        job.filesTotal = preview.fileCount;
        job.bytesTotal = preview.totalBytes;
      });
      final free = await widget.services.files.freeBytes(parent);
      if (!mounted || _archiveJob != job) return;
      if (free >= 0 && free < preview.totalBytes + 16 * 1024 * 1024) {
        setState(() => _archiveJob = null);
        message(context, '可用空间不足，需要约 ${formatBytes(preview.totalBytes)}');
        return;
      }

      String? password;
      String? passwordError;
      while (true) {
        if (preview.encrypted) {
          final entered = await showDialog<String>(
            context: context,
            builder: (_) => _ArchivePasswordDialog(
              name: entry.name,
              errorText: passwordError,
            ),
          );
          if (!mounted || _archiveJob != job) return;
          if (entered == null) {
            setState(() => _archiveJob = null);
            return;
          }
          password = entered;
        }
        final extraction = ArchiveExtraction(
          request: ArchiveExtractionRequest(
            archivePath: entry.path,
            parentDirectory: parent,
            folderName: archiveFolderNameFromPath(entry.path),
            password: preview.encrypted ? password : null,
          ),
          onProgress: (progress) {
            if (!mounted || _archiveJob != job) return;
            setState(() {
              job.filesDone = progress.filesDone;
              job.filesTotal = progress.filesTotal;
              job.bytesDone = progress.bytesDone;
              job.bytesTotal = progress.bytesTotal;
              job.currentName = progress.currentName;
            });
          },
        );
        job.cancel = extraction.cancel;
        setState(() {
          job.filesDone = 0;
          job.bytesDone = 0;
          job.currentName = '';
        });
        try {
          final result = await extraction.start();
          if (!mounted) return;
          setState(() => _archiveJob = null);
          await _load();
          if (!mounted) return;
          final skipped = result.skipped > 0 ? '，跳过 ${result.skipped} 项' : '';
          message(context, '已解压到 ${p.basename(result.directory)}$skipped');
          return;
        } on ArchivePasswordException catch (error) {
          if (!mounted || _archiveJob != job) return;
          if (!preview.encrypted) {
            setState(() => _archiveJob = null);
            message(context, errorText(error));
            return;
          }
          passwordError = errorText(error);
          job.cancel = null;
        } on ArchiveExtractionCancelled {
          if (!mounted) return;
          setState(() => _archiveJob = null);
          message(context, '已取消解压');
          return;
        } catch (error) {
          if (!mounted) return;
          setState(() => _archiveJob = null);
          message(context, errorText(error));
          return;
        }
      }
    } catch (error) {
      if (!mounted || _archiveJob != job) return;
      setState(() => _archiveJob = null);
      message(context, errorText(error));
    }
  }

  Future<void> _compress(_LocalFile entry) async {
    final active = _archiveJob;
    if (active != null) {
      message(context, '正在${active.actionLabel} ${active.name}，请稍候');
      return;
    }
    final format = await showDialog<ArchiveFormat>(
      context: context,
      builder: (_) => const _ArchiveCompressionDialog(),
    );
    if (!mounted || format == null) return;
    if (_archiveJob != null) {
      message(context, '另一个压缩任务正在进行，请稍候');
      return;
    }
    final job = _ArchiveJob(kind: _ArchiveJobKind.compress, name: entry.name);
    setState(() => _archiveJob = job);
    final compression = ArchiveCompression(
      request: ArchiveCompressionRequest(
        sourcePath: entry.path,
        parentDirectory: p.dirname(entry.path),
        targetName: archiveCompressionName(entry.name, format),
        format: format,
      ),
      onProgress: (progress) {
        if (!mounted || _archiveJob != job) return;
        setState(() {
          job.filesDone = progress.filesDone;
          job.filesTotal = progress.filesTotal;
          job.bytesDone = progress.bytesDone;
          job.bytesTotal = progress.bytesTotal;
          job.currentName = progress.currentName;
        });
      },
    );
    job.cancel = compression.cancel;
    setState(() {});
    try {
      final result = await compression.start();
      if (!mounted) return;
      setState(() => _archiveJob = null);
      await _load();
      if (!mounted) return;
      final skipped = result.skipped > 0 ? '，跳过 ${result.skipped} 项' : '';
      message(context, '已压缩为 ${p.basename(result.path)}$skipped');
    } on ArchiveCompressionCancelled {
      if (!mounted) return;
      setState(() => _archiveJob = null);
      message(context, '已取消压缩');
    } catch (error) {
      if (!mounted) return;
      setState(() => _archiveJob = null);
      message(context, errorText(error));
    }
  }

  Future<void> _share(_LocalFile entry) async {
    try {
      final box = context.findRenderObject() as RenderBox?;
      final origin = box != null && box.hasSize && !box.size.isEmpty
          ? box.localToGlobal(Offset.zero) & box.size
          : null;
      await _actions.share(entry.path, entry.name, origin: origin);
    } catch (error) {
      if (mounted) message(context, errorText(error));
    }
  }

  Future<void> _newFolder() async {
    final directory = _current;
    final ops = _operations;
    if (directory == null || ops == null) return;
    final input = await askText(context, '新建文件夹', hint: '文件夹名称');
    if (!mounted || input == null) return;
    final name = input.trim();
    final error = validateLocalFileName(name);
    if (error != null) {
      message(context, error);
      return;
    }
    try {
      await ops.createFolder(directory, name);
      if (!mounted) return;
      await _load();
    } catch (error) {
      if (mounted) message(context, errorText(error));
    }
  }

  Future<void> _importFile() async {
    final directory = _current;
    final ops = _operations;
    if (directory == null || ops == null) return;
    XFile? picked;
    try {
      picked = await openFile(
        acceptedTypeGroups: const [XTypeGroup(label: '所有文件')],
      );
    } catch (error) {
      if (mounted) message(context, errorText(error));
      return;
    }
    if (!mounted || picked == null) return;
    final source = File(picked.path);
    if (!await source.exists()) {
      if (mounted) message(context, '选择的文件不存在');
      return;
    }
    final preferred = localFilesImportName(p.basename(picked.path));
    var name = preferred;
    var replace = false;
    final existing = p.join(directory, name);
    if (await FileSystemEntity.type(existing, followLinks: false) !=
        FileSystemEntityType.notFound) {
      if (!mounted) return;
      final choice = await _askImportConflict(name);
      if (choice == null || !mounted) return;
      if (choice == 'replace') {
        replace = true;
      } else {
        name = await ops.availableName(directory, preferred);
      }
    }
    try {
      final size = await source.length();
      final free = await widget.services.files.freeBytes(directory);
      if (free >= 0 && free < size + 1024 * 1024) {
        if (mounted) message(context, '剩余空间不足');
        return;
      }
    } catch (_) {}
    try {
      await ops.importFile(
        picked.path,
        directory,
        name: name,
        replace: replace,
      );
      if (!mounted) return;
      await _load();
      if (mounted) message(context, '已导入 $name');
    } catch (error) {
      if (mounted) message(context, errorText(error));
    }
  }

  Future<String?> _askImportConflict(String name) => showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('同名文件已存在'),
      content: Text('要导入的“$name”已存在。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, 'keep'),
          child: const Text('保留两者'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, 'replace'),
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(dialogContext).colorScheme.error,
          ),
          child: const Text('替换'),
        ),
      ],
    ),
  );

  Future<void> _rename(_LocalFile entry) async {
    final ops = _operations;
    if (ops == null) return;
    final input = await askText(context, '重命名', initial: entry.name);
    if (!mounted || input == null) return;
    final name = input.trim();
    if (name == entry.name) return;
    final error = validateLocalFileName(name);
    if (error != null) {
      message(context, error);
      return;
    }
    try {
      final next = await ops.rename(entry.path, name);
      await widget.services.downloads.retargetSavedPaths(entry.path, next);
      if (!mounted) return;
      await _load();
    } catch (error) {
      if (mounted) message(context, errorText(error));
    }
  }

  Future<void> _move(_LocalFile entry) async {
    await _moveEntries([entry]);
  }

  List<_LocalFile> get _selectedEntries {
    final entries = _entries;
    if (entries == null) return const [];
    return entries
        .where((entry) => _selectedPaths.contains(entry.path))
        .toList(growable: false);
  }

  Future<void> _moveSelected() => _moveEntries(_selectedEntries);

  Future<void> _moveEntries(List<_LocalFile> entries) async {
    final ops = _operations;
    final root = _root;
    if (ops == null || root == null || entries.isEmpty) return;
    final destination = await _pickDestination(entries, copy: false);
    if (!mounted || destination == null) return;
    var moved = 0, skipped = 0;
    String? firstError;
    for (final entry in entries) {
      if (p.equals(p.dirname(entry.path), destination)) {
        skipped++;
        continue;
      }
      try {
        final next = await ops.move(entry.path, destination);
        await widget.services.downloads.retargetSavedPaths(entry.path, next);
        moved++;
      } catch (error) {
        firstError ??= errorText(error);
      }
    }
    if (!mounted) return;
    _finishBatchOperation();
    await _load();
    if (!mounted) return;
    message(
      context,
      _batchMessage(
        '已移动',
        moved,
        skipped: skipped,
        failed: entries.length - moved - skipped,
        firstError: firstError,
      ),
    );
  }

  Future<void> _copySelected() async {
    final entries = _selectedEntries;
    final ops = _operations;
    if (ops == null || entries.isEmpty) return;
    final destination = await _pickDestination(entries, copy: true);
    if (!mounted || destination == null) return;
    var copied = 0, skipped = 0;
    String? firstError;
    for (final entry in entries) {
      try {
        final result = await ops.copy(entry.path, destination);
        skipped += result.skipped;
        copied++;
      } catch (error) {
        firstError ??= errorText(error);
      }
    }
    if (!mounted) return;
    _finishBatchOperation();
    await _load();
    if (!mounted) return;
    message(
      context,
      _batchMessage(
        '已复制',
        copied,
        skipped: skipped,
        failed: entries.length - copied,
        firstError: firstError,
      ),
    );
  }

  Future<String?> _pickDestination(
    List<_LocalFile> entries, {
    required bool copy,
  }) {
    final root = _root;
    if (root == null || entries.isEmpty) return Future.value(null);
    return showDialog<String>(
      context: context,
      builder: (_) => _DestinationDialog(
        root: root,
        initialDirectory: p.dirname(entries.first.path),
        sourcePaths: entries.map((entry) => entry.path).toList(growable: false),
        sourceDirectories: entries
            .where((entry) => entry.isDirectory)
            .map((entry) => entry.path)
            .toList(growable: false),
        copy: copy,
      ),
    );
  }

  Future<void> _renameSelected() async {
    final entries = _selectedEntries;
    final ops = _operations;
    if (ops == null || entries.isEmpty) return;
    final existingNames =
        _entries?.map((entry) => entry.name).toSet() ?? <String>{};
    final newNames = await showDialog<List<String>>(
      context: context,
      builder: (_) =>
          _BatchRenameDialog(entries: entries, existingNames: existingNames),
    );
    if (!mounted || newNames == null) return;
    var renamed = 0, skipped = 0;
    String? firstError;
    for (var i = 0; i < entries.length && i < newNames.length; i++) {
      final entry = entries[i];
      final newName = newNames[i];
      if (newName == entry.name) {
        skipped++;
        continue;
      }
      try {
        final next = await ops.rename(entry.path, newName);
        await widget.services.downloads.retargetSavedPaths(entry.path, next);
        renamed++;
      } catch (error) {
        firstError ??= errorText(error);
      }
    }
    if (!mounted) return;
    _finishBatchOperation();
    await _load();
    if (!mounted) return;
    message(
      context,
      _batchMessage(
        '已重命名',
        renamed,
        skipped: skipped,
        failed: entries.length - renamed - skipped,
        firstError: firstError,
      ),
    );
  }

  void _finishBatchOperation() {
    setState(() {
      _selectionMode = false;
      _selectedPaths.clear();
    });
    _syncSelection();
  }

  String _batchMessage(
    String action,
    int succeeded, {
    int skipped = 0,
    int failed = 0,
    String? firstError,
  }) {
    final parts = <String>['$action $succeeded 项'];
    if (skipped > 0) parts.add('跳过 $skipped 项');
    if (failed > 0) parts.add('$failed 项失败：${firstError ?? '未知错误'}');
    return parts.join('，');
  }

  Future<void> _deleteSelected() async {
    final entries = _entries;
    if (entries == null) return;
    await _deleteEntries(
      entries
          .where((entry) => _selectedPaths.contains(entry.path))
          .toList(growable: false),
    );
  }

  int _downloadReferenceCount(List<_LocalFile> entries) {
    var count = 0;
    for (final task in widget.services.downloads.tasks) {
      final saved = task.savedPath;
      if (saved == null || saved.isEmpty) continue;
      if (entries.any(
        (entry) => p.equals(entry.path, saved) || p.isWithin(entry.path, saved),
      )) {
        count++;
      }
    }
    return count;
  }

  Future<void> _deleteEntries(List<_LocalFile> entries) async {
    final ops = _operations;
    if (ops == null || entries.isEmpty) return;
    final refs = _downloadReferenceCount(entries);
    final names = entries.take(4).map((entry) => entry.name).join('、');
    final more = entries.length > 4 ? ' 等 ${entries.length} 项' : '';
    final what = entries.length == 1 ? '“$names”' : '“$names”$more';
    final body =
        '$what 删除后不可恢复。'
        '${refs > 0 ? '\n其中 $refs 条下载记录将显示“文件不存在”。' : ''}';
    final approved = await confirm(
      context,
      '删除 ${entries.length} 项？',
      body,
      action: '删除',
      destructive: true,
    );
    if (!approved || !mounted) return;
    var deleted = 0;
    String? firstError;
    for (final entry in entries) {
      try {
        await ops.delete(entry.path);
        deleted++;
      } catch (error) {
        firstError ??= errorText(error);
      }
    }
    if (!mounted) return;
    setState(() {
      _selectionMode = false;
      _selectedPaths.clear();
    });
    _syncSelection();
    await _load();
    if (!mounted) return;
    if (deleted == entries.length) {
      message(context, '已删除 $deleted 项');
    } else {
      message(
        context,
        '已删除 $deleted 项，${entries.length - deleted} 项失败：${firstError ?? '未知错误'}',
      );
    }
  }

  Future<void> _activate(_LocalFile entry) async {
    if (entry.isDirectory) {
      _openDirectory(entry.path);
      return;
    }
    await _openFile(entry);
  }

  Future<void> _doubleTapFile(_LocalFile entry) async {
    ArchiveFormat? detected;
    try {
      detected = await detectArchiveFormat(entry.path);
    } catch (_) {
      // Let the normal open path explain an unreadable file.
    }
    if (!mounted) return;
    if (detected != null || isSupportedArchiveName(entry.name)) {
      await _extract(entry);
      return;
    }
    await _activate(entry);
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
    // Other file types have no built-in preview; keep the tap silent.
  }
}

class _ArchiveCompressionDialog extends StatefulWidget {
  const _ArchiveCompressionDialog();

  @override
  State<_ArchiveCompressionDialog> createState() =>
      _ArchiveCompressionDialogState();
}

class _ArchiveCompressionDialogState extends State<_ArchiveCompressionDialog> {
  ArchiveFormat _format = ArchiveFormat.zip;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('压缩格式'),
      content: RadioGroup<ArchiveFormat>(
        groupValue: _format,
        onChanged: (value) {
          if (value != null) setState(() => _format = value);
        },
        child: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            RadioListTile<ArchiveFormat>(
              key: Key('local-files-compress-format-zip'),
              value: ArchiveFormat.zip,
              title: Text('ZIP'),
              subtitle: Text('通用格式'),
            ),
            RadioListTile<ArchiveFormat>(
              key: Key('local-files-compress-format-dzip'),
              value: ArchiveFormat.dzip,
              title: Text('DZIP'),
              subtitle: Text('解压专家格式'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('local-files-compress-cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('local-files-compress-confirm'),
          onPressed: () => Navigator.pop(context, _format),
          child: const Text('压缩'),
        ),
      ],
    );
  }
}

class _ArchivePasswordDialog extends StatefulWidget {
  const _ArchivePasswordDialog({required this.name, this.errorText});

  final String name;
  final String? errorText;

  @override
  State<_ArchivePasswordDialog> createState() => _ArchivePasswordDialogState();
}

class _ArchivePasswordDialogState extends State<_ArchivePasswordDialog> {
  final _password = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _error = widget.errorText;
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _password.text;
    if (value.isEmpty) {
      setState(() => _error = '请输入密码');
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('压缩包已加密'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${widget.name} 需要密码才能解压。'),
            const SizedBox(height: 12),
            TextField(
              key: const Key('local-files-archive-password'),
              controller: _password,
              autofocus: true,
              obscureText: true,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: '密码',
                errorText: _error,
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('local-files-archive-password-cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('local-files-archive-password-submit'),
          onPressed: _submit,
          child: const Text('解压'),
        ),
      ],
    );
  }
}

enum _BatchRenameMode { sequence, replace, affix }

class _BatchRenamePlan {
  const _BatchRenamePlan(this.name, this.error);

  final String name;
  final String? error;
}

class _BatchRenameDialog extends StatefulWidget {
  const _BatchRenameDialog({
    required this.entries,
    required this.existingNames,
  });

  final List<_LocalFile> entries;
  final Set<String> existingNames;

  @override
  State<_BatchRenameDialog> createState() => _BatchRenameDialogState();
}

class _BatchRenameDialogState extends State<_BatchRenameDialog> {
  _BatchRenameMode _mode = _BatchRenameMode.sequence;
  final _base = TextEditingController(text: '新名称');
  final _start = TextEditingController(text: '1');
  final _find = TextEditingController();
  final _replace = TextEditingController();
  final _affix = TextEditingController();
  bool _affixAtEnd = false;

  @override
  void dispose() {
    _base.dispose();
    _start.dispose();
    _find.dispose();
    _replace.dispose();
    _affix.dispose();
    super.dispose();
  }

  String _extensionOf(_LocalFile entry) =>
      entry.isDirectory ? '' : p.extension(entry.name);

  List<_BatchRenamePlan> _plans() {
    final entries = widget.entries;
    String? modeError;
    final candidates = <String>[];
    switch (_mode) {
      case _BatchRenameMode.sequence:
        final base = _base.text.trim();
        final start = int.tryParse(_start.text.trim());
        if (base.isEmpty) {
          modeError = '请输入基名';
        } else if (start == null || start < 0) {
          modeError = '请输入有效的起始序号';
        }
        for (var i = 0; i < entries.length; i++) {
          candidates.add(
            modeError == null
                ? '$base${start! + i}${_extensionOf(entries[i])}'
                : '',
          );
        }
      case _BatchRenameMode.replace:
        final needle = _find.text;
        if (needle.isEmpty) modeError = '请输入查找内容';
        for (final entry in entries) {
          candidates.add(
            modeError == null
                ? entry.name.replaceAll(needle, _replace.text)
                : '',
          );
        }
      case _BatchRenameMode.affix:
        final extra = _affix.text;
        if (extra.isEmpty) modeError = '请输入要添加的文本';
        for (final entry in entries) {
          final extension = _extensionOf(entry);
          final stem = entry.name.substring(
            0,
            entry.name.length - extension.length,
          );
          candidates.add(
            modeError == null
                ? _affixAtEnd
                      ? '$stem$extra$extension'
                      : '$extra${entry.name}'
                : '',
          );
        }
    }
    final counts = <String, int>{};
    for (final candidate in candidates) {
      if (candidate.isEmpty) continue;
      counts[candidate] = (counts[candidate] ?? 0) + 1;
    }
    return List.generate(entries.length, (index) {
      final entry = entries[index];
      final candidate = candidates[index];
      String? error = modeError;
      error ??= validateLocalFileName(candidate);
      if (error == null && candidate != entry.name) {
        if (widget.existingNames.contains(candidate)) {
          error = '同名文件或文件夹已存在';
        } else if ((counts[candidate] ?? 0) > 1) {
          error = '批内名称重复';
        }
      }
      return _BatchRenamePlan(candidate, error);
    });
  }

  void _refresh() => setState(() {});

  List<Widget> _buildFields() {
    switch (_mode) {
      case _BatchRenameMode.sequence:
        return [
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('local-files-batch-rename-base'),
                  controller: _base,
                  onChanged: (_) => _refresh(),
                  decoration: const InputDecoration(
                    labelText: '基名',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 110,
                child: TextField(
                  key: const Key('local-files-batch-rename-start'),
                  controller: _start,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => _refresh(),
                  decoration: const InputDecoration(
                    labelText: '起始序号',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
        ];
      case _BatchRenameMode.replace:
        return [
          TextField(
            key: const Key('local-files-batch-rename-find'),
            controller: _find,
            onChanged: (_) => _refresh(),
            decoration: const InputDecoration(
              labelText: '查找',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('local-files-batch-rename-replace'),
            controller: _replace,
            onChanged: (_) => _refresh(),
            decoration: const InputDecoration(
              labelText: '替换为',
              border: OutlineInputBorder(),
            ),
          ),
        ];
      case _BatchRenameMode.affix:
        return [
          TextField(
            key: const Key('local-files-batch-rename-affix'),
            controller: _affix,
            onChanged: (_) => _refresh(),
            decoration: const InputDecoration(
              labelText: '要添加的文本',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('前缀')),
                ButtonSegment(value: true, label: Text('后缀')),
              ],
              selected: {_affixAtEnd},
              onSelectionChanged: (values) {
                if (values.isNotEmpty) {
                  setState(() => _affixAtEnd = values.first);
                }
              },
            ),
          ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final plans = _plans();
    final hasError = plans.any((plan) => plan.error != null);
    final errorColor = Theme.of(context).colorScheme.error;
    return AlertDialog(
      title: const Text('批量重命名'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<_BatchRenameMode>(
              segments: const [
                ButtonSegment(
                  value: _BatchRenameMode.sequence,
                  label: Text('序号'),
                ),
                ButtonSegment(
                  value: _BatchRenameMode.replace,
                  label: Text('替换'),
                ),
                ButtonSegment(
                  value: _BatchRenameMode.affix,
                  label: Text('前后缀'),
                ),
              ],
              selected: {_mode},
              onSelectionChanged: (values) {
                if (values.isNotEmpty) {
                  setState(() => _mode = values.first);
                }
              },
            ),
            const SizedBox(height: 12),
            ..._buildFields(),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 190),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: plans.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (context, index) {
                  final entry = widget.entries[index];
                  final plan = plans[index];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${entry.name}  →  ${plan.name}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                      if (plan.error != null)
                        Text(
                          plan.error!,
                          style: TextStyle(fontSize: 11, color: errorColor),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('local-files-batch-rename-cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('local-files-batch-rename-confirm'),
          onPressed: hasError
              ? null
              : () => Navigator.pop(
                  context,
                  plans.map((plan) => plan.name).toList(growable: false),
                ),
          child: const Text('重命名'),
        ),
      ],
    );
  }
}

class _DestinationDialog extends StatefulWidget {
  const _DestinationDialog({
    required this.root,
    required this.initialDirectory,
    required this.sourcePaths,
    required this.sourceDirectories,
    required this.copy,
  });

  final String root, initialDirectory;
  final List<String> sourcePaths, sourceDirectories;
  final bool copy;

  @override
  State<_DestinationDialog> createState() => _DestinationDialogState();
}

class _DestinationDialogState extends State<_DestinationDialog> {
  late String _current = widget.initialDirectory;
  List<Directory> _folders = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final dirs = await Directory(_current)
          .list(followLinks: false)
          .where(
            (entity) =>
                entity is Directory && !p.basename(entity.path).startsWith('.'),
          )
          .cast<Directory>()
          .toList();
      dirs.sort(
        (a, b) => p
            .basename(a.path)
            .toLowerCase()
            .compareTo(p.basename(b.path).toLowerCase()),
      );
      if (!mounted) return;
      setState(() {
        _folders = dirs;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _folders = const [];
        _loading = false;
        _error = errorText(error);
      });
    }
  }

  void _enter(String path) {
    setState(() {
      _current = path;
      _folders = const [];
    });
    _load();
  }

  bool get _sameParent =>
      widget.sourcePaths.isNotEmpty &&
      widget.sourcePaths.every(
        (source) => p.equals(p.dirname(source), _current),
      );

  bool get _insideSource => widget.sourceDirectories.any(
    (source) => p.equals(_current, source) || p.isWithin(source, _current),
  );

  bool get _canMove => !_insideSource && (widget.copy || !_sameParent);

  @override
  Widget build(BuildContext context) {
    final relative = p.relative(_current, from: widget.root);
    final label = relative == '.' ? p.basename(widget.root) : relative;
    return AlertDialog(
      title: Text(widget.copy ? '复制到' : '移动到'),
      content: SizedBox(
        width: 360,
        height: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (!p.equals(_current, widget.root))
                  IconButton(
                    key: const Key('local-files-move-up'),
                    tooltip: '上一级',
                    onPressed: () => _enter(p.dirname(_current)),
                    icon: const Icon(CupertinoIcons.chevron_left),
                  ),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const Divider(),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                  ? Center(child: Text(_error!, textAlign: TextAlign.center))
                  : _folders.isEmpty
                  ? const Center(child: Text('没有子文件夹'))
                  : ListView.builder(
                      itemCount: _folders.length,
                      itemBuilder: (context, index) {
                        final folder = _folders[index];
                        return ListTile(
                          key: ValueKey(
                            'move-folder-${p.basename(folder.path)}',
                          ),
                          title: Text(p.basename(folder.path)),
                          trailing: const Icon(
                            CupertinoIcons.chevron_right,
                            size: 18,
                          ),
                          onTap: () => _enter(folder.path),
                        );
                      },
                    ),
            ),
            if (!_canMove)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _insideSource
                      ? (widget.copy ? '不能复制到自身或子目录' : '不能移动到自身或子目录')
                      : '文件已经在这个文件夹中',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('local-files-move-here'),
          onPressed: _canMove ? () => Navigator.pop(context, _current) : null,
          child: Text(widget.copy ? '复制到这里' : '移动到这里'),
        ),
      ],
    );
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
