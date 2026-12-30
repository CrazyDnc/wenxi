import 'dart:ui' as ui;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../app_services.dart';
import '../domain/list_sort.dart';
import '../domain/uploads.dart';
import '../upload/upload_task.dart';
import '../transfer/rapid_transfer_task.dart';
import 'rapid_transfers_page.dart';
import 'browser_page.dart';
import 'common.dart';
import 'app_context_menu.dart';
import 'app_popup_menu.dart';
import 'download_progress.dart';
import 'transfer_widgets.dart';
import 'download_concurrency_dialog.dart';
import 'list_sort_menu.dart';

typedef _UploadListEntry = ({UploadTask? upload, RapidTransferTask? cross});

class UploadsPage extends StatefulWidget {
  const UploadsPage(this.services, {super.key, this.active = true});
  final AppServices services;
  final bool active;
  @override
  State<UploadsPage> createState() => _UploadsPageState();
}

class _UploadsPageState extends State<UploadsPage> with WidgetsBindingObserver {
  int filter = 0;
  bool foreground = true, detailsOpen = false, continuing = false;
  bool _selecting = false, _batching = false;
  String? _selectionNotice;
  final _selected = <String>{};
  final busyIds = <String>{}, busyCrossIds = <String>{};
  Color get accent => themeCompanion(context);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.services.uploads.addListener(_pruneSelection);
    widget.services.rapidTransfers.addListener(_pruneSelection);
  }

  @override
  void didUpdateWidget(UploadsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active && oldWidget.active) {
      _selected.clear();
      _selecting = false;
      _selectionNotice = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => foreground = state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.services.uploads.removeListener(_pruneSelection);
    widget.services.rapidTransfers.removeListener(_pruneSelection);
    super.dispose();
  }

  bool accepts(UploadTask t, int value) => switch (value) {
    1 => t.active,
    2 => t.status == UploadStatus.completed,
    3 => t.canRetry,
    _ => true,
  };

  bool acceptsCross(RapidTransferTask t, int value) => switch (value) {
    1 => t.active,
    2 => t.status == RapidTaskStatus.completed && !t.canRetry,
    3 => t.canRetry,
    _ => true,
  };

  String _uploadKey(String id) => 'upload:$id';
  String _crossKey(String id) => 'cross:$id';
  String _entryKey(_UploadListEntry entry) => entry.upload != null
      ? _uploadKey(entry.upload!.id)
      : _crossKey(entry.cross!.id);

  void _pruneSelection() {
    if (!mounted || !_selecting) return;
    final visible = <String>{
      for (final t in widget.services.uploads.tasks)
        if (accepts(t, filter)) _uploadKey(t.id),
      for (final t in widget.services.rapidTransfers.tasks)
        if (acceptsCross(t, filter)) _crossKey(t.id),
    };
    if (_selected.every(visible.contains) && visible.isNotEmpty) return;
    setState(() {
      _selected.removeWhere((key) => !visible.contains(key));
      if (visible.isEmpty) _selecting = false;
    });
  }

  void _toggleTasks(Iterable<String> keys) {
    if (_batching) return;
    final ids = keys.toList(growable: false);
    if (ids.isEmpty) return;
    if (!_selecting) ScaffoldMessenger.of(context).removeCurrentSnackBar();
    setState(() {
      _selecting = true;
      _selectionNotice = null;
      if (ids.every(_selected.contains)) {
        _selected.removeAll(ids);
      } else {
        _selected.addAll(ids);
      }
    });
  }

  void _exitSelection() {
    if (_batching) return;
    setState(() {
      _selecting = false;
      _selected.clear();
      _selectionNotice = null;
    });
  }

  void _beginSelection() {
    if (_batching || _selecting) return;
    setState(() {
      _selecting = true;
      _selectionNotice = null;
    });
  }

  String _entryName(_UploadListEntry entry) =>
      entry.upload?.name ?? entry.cross!.name;

  bool _entryActive(_UploadListEntry entry) =>
      entry.upload?.active ?? entry.cross!.active;

  Future<void> action(UploadTask t, Future<void> Function() work) async {
    if (!mounted || continuing || !busyIds.add(t.id)) return;
    setState(() {});
    try {
      await work();
    } catch (e) {
      if (mounted) message(context, errorText(e));
    } finally {
      if (mounted) setState(() => busyIds.remove(t.id));
    }
  }

  Future<void> _continueAll() async {
    if (!mounted ||
        continuing ||
        _batching ||
        busyIds.isNotEmpty ||
        busyCrossIds.isNotEmpty) {
      return;
    }
    final uploads = widget.services.uploads;
    final transfers = widget.services.rapidTransfers;
    // Capture once: a task that fails again must wait for the next user action.
    final candidates = [
      for (final t in uploads.tasks.where((t) => t.canRetry))
        (id: t.id, cross: false),
      for (final t in transfers.tasks.where((t) => t.canRetry))
        (id: t.id, cross: true),
    ];
    if (candidates.isEmpty) return;
    setState(() => continuing = true);
    var queued = 0, failed = 0;
    String? firstError;
    try {
      for (final candidate in candidates) {
        final retryable = candidate.cross
            ? transfers.task(candidate.id)?.canRetry == true
            : uploads.task(candidate.id)?.canRetry == true;
        if (!retryable) continue;
        try {
          if (candidate.cross) {
            await transfers.retry(candidate.id);
          } else {
            await uploads.retry(candidate.id);
          }
          queued++;
        } catch (e) {
          failed++;
          firstError ??= errorText(e);
        }
      }
      if (mounted) {
        message(
          context,
          failed == 0
              ? '已加入队列 $queued 个任务'
              : '已加入队列 $queued 个任务；$failed 个未能继续：$firstError',
        );
      }
    } finally {
      if (mounted) setState(() => continuing = false);
    }
  }

  Future<void> _confirmDelete(Iterable<String> keys) async {
    if (_batching) return;
    final fixed = keys.toSet();
    final entries = [
      for (final t in widget.services.uploads.tasks)
        if (fixed.contains(_uploadKey(t.id))) (upload: t, cross: null),
      for (final t in widget.services.rapidTransfers.tasks)
        if (fixed.contains(_crossKey(t.id))) (upload: null, cross: t),
    ];
    if (entries.isEmpty) return;
    final active = entries.any(_entryActive);
    final cross = entries.any((entry) => entry.cross != null);
    final count = entries.length;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(active ? '删除 $count 个任务' : '删除 $count 条上传记录'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final entry in entries.take(3))
                Text(
                  _entryName(entry),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              if (count > 3) Text('等 $count 个任务'),
              const SizedBox(height: 12),
              const Text('网盘中已上传的文件和本地原文件都会保留。'),
              if (cross) ...[
                const SizedBox(height: 8),
                const Text('跨盘传输任务的中转缓存会一并清理，目标网盘中已保存的文件会保留。'),
              ],
              if (active) ...[
                const SizedBox(height: 8),
                const Text('正在进行的任务会先停止；未完成的任务删除后无法继续，需要重新开始。'),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const Key('uploads-confirm-delete'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (approved == true && mounted) await _deleteKeys(fixed);
  }

  Future<void> _deleteSelectedDialog() {
    final keys = _selected.toList(growable: false);
    return _confirmDelete(keys);
  }

  Future<void> _deleteKeys(Iterable<String> keys) async {
    if (_batching) return;
    final fixed = keys.toSet();
    final uploadIds = [
      for (final t in widget.services.uploads.tasks)
        if (fixed.contains(_uploadKey(t.id))) t.id,
    ];
    final crossIds = [
      for (final t in widget.services.rapidTransfers.tasks)
        if (fixed.contains(_crossKey(t.id))) t.id,
    ];
    if (uploadIds.isEmpty && crossIds.isEmpty) return;
    setState(() {
      _batching = true;
      _selectionNotice = null;
    });
    TransferTaskRemovalResult? uploadResult, crossResult;
    try {
      await busy(
        context,
        () async {
          if (uploadIds.isNotEmpty) {
            uploadResult = await widget.services.uploads.removeAll(uploadIds);
          }
          if (crossIds.isNotEmpty) {
            crossResult = await widget.services.rapidTransfers.removeAll(
              crossIds,
            );
          }
        },
        label: '正在删除 ${uploadIds.length + crossIds.length} 个任务…',
        cancellable: false,
      );
    } finally {
      if (mounted) setState(() => _batching = false);
    }
    if (!mounted || (uploadResult == null && crossResult == null)) return;
    final removedKeys = <String>{};
    final failed = <String, Object>{};
    if (uploadResult case final result?) {
      removedKeys.addAll(result.succeeded.map(_uploadKey));
      removedKeys.addAll(result.skipped.map(_uploadKey));
      failed.addAll({
        for (final entry in result.failed.entries)
          _uploadKey(entry.key): entry.value,
      });
    }
    if (crossResult case final result?) {
      removedKeys.addAll(result.succeeded.map(_crossKey));
      removedKeys.addAll(result.skipped.map(_crossKey));
      failed.addAll({
        for (final entry in result.failed.entries)
          _crossKey(entry.key): entry.value,
      });
    }
    final removed =
        (uploadResult?.succeeded.length ?? 0) +
        (crossResult?.succeeded.length ?? 0);
    final notice = failed.isEmpty
        ? '已删除 $removed 个任务'
        : '已删除 $removed 个任务，${failed.length} 项失败，失败项已保留：${errorText(failed.values.first)}';
    setState(() {
      _selected.removeAll(removedKeys);
      if (_selected.isEmpty) _selecting = false;
      _selectionNotice = failed.isEmpty ? null : notice;
    });
    if (failed.isNotEmpty && _selecting) return;
    if (removed > 0 || failed.isNotEmpty) {
      message(context, notice);
    } else {
      message(context, '所选任务已不存在');
    }
  }

  Future<void> cancel(UploadTask t) async {
    if (await confirm(
      context,
      '取消上传',
      t.isFolder ? '停止这个文件夹的上传？已完成的文件会保留，继续时只上传未完成文件。' : '停止这个文件的上传？重新上传会从头开始。',
    )) {
      if (mounted) await action(t, () => widget.services.uploads.cancel(t.id));
    }
  }

  Future<void> openFolder(UploadTask t) async {
    final session = await busy(
      context,
      () => widget.services.cloud.reopenSpace(t.session),
      label: '正在打开目标目录…',
    );
    if (!mounted || session == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => BrowserPage(
          widget.services,
          session,
          initialTrail: [
            (session.rootId, '全部文件'),
            if (t.parent != session.rootId) (t.parent, t.folderName),
          ],
          highlightedFileId: t.fileId.isEmpty ? null : t.fileId,
        ),
      ),
    );
  }

  Color _tint(UploadTask t) => switch (t.status) {
    UploadStatus.completed => const Color(0xff30b866),
    UploadStatus.failed || UploadStatus.interrupted => const Color(0xffe05a51),
    UploadStatus.pending || UploadStatus.running => accent,
    _ => secondary(context),
  };

  String _amount(UploadTask t) => t.isFolder
      ? '${t.folder!.completedFiles}/${t.folder!.files.length} 个文件 · ${t.folder!.directories.length} 个目录 · ${formatBytes(t.sent.clamp(0, t.size))} / ${formatBytes(t.size)}'
      : t.status == UploadStatus.running && t.phase == UploadPhase.uploading
      ? '${formatBytes(t.sent.clamp(0, t.size))} / ${formatBytes(t.size)}'
      : formatBytes(t.size);

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([
      widget.services.uploads,
      widget.services.rapidTransfers,
      widget.services.store,
    ]),
    builder: (context, _) {
      final all = widget.services.uploads.tasks;
      final cross = widget.services.rapidTransfers.tasks;
      final sort = ListSort.parse(widget.services.store.data['uploadSort']);
      final compare = sort.comparator<_UploadListEntry>(
        time: (t) => t.upload?.createdAt ?? t.cross!.createdAt,
        name: (t) => t.upload?.name ?? t.cross!.folderName,
        size: (t) =>
            t.upload?.size ??
            t.cross!.selections.fold<int>(0, (sum, f) => sum + f.size),
        fallback: (x, y) => (y.upload?.createdAt ?? y.cross!.createdAt)
            .compareTo(x.upload?.createdAt ?? x.cross!.createdAt),
      );
      final tasks =
          <_UploadListEntry>[
            for (final t in all.where((t) => accepts(t, filter)))
              (upload: t, cross: null),
            for (final t in cross.where((t) => acceptsCross(t, filter)))
              (upload: null, cross: t),
          ]..sort((a, b) {
            int rank(_UploadListEntry t) =>
                t.upload?.status == UploadStatus.running ||
                    t.cross?.status == RapidTaskStatus.running
                ? 0
                : (t.upload?.active ?? t.cross!.active)
                ? 1
                : (t.upload?.canRetry ?? t.cross!.canRetry)
                ? 2
                : 3;
            final order = rank(a).compareTo(rank(b));
            if (order != 0) return order;
            if (sort.isDefault) {
              return (b.upload?.createdAt ?? b.cross!.createdAt).compareTo(
                a.upload?.createdAt ?? a.cross!.createdAt,
              );
            }
            return compare(a, b);
          });
      final indices = {
        for (var i = 0; i < tasks.length; i++)
          ValueKey(tasks[i].upload?.id ?? tasks[i].cross!.id): i,
      };
      return PopScope(
        canPop: !widget.active || !_selecting,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && widget.active && _selecting) _exitSelection();
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TransferFilterBar(
              entries: [
                for (var i = 0; i < 4; i++)
                  (
                    ['全部', '进行中', '已完成', '待处理'][i],
                    all.where((t) => accepts(t, i)).length +
                        cross.where((t) => acceptsCross(t, i)).length,
                  ),
              ],
              selected: filter,
              onSelected: _batching
                  ? null
                  : (value) => setState(() {
                      if (filter == value) return;
                      filter = value;
                      _selected.clear();
                      _selecting = false;
                      _selectionNotice = null;
                    }),
              accent: accent,
              keyPrefix: 'upload-filter',
            ),
            if (_selecting)
              _selectionBar(tasks)
            else ...[
              _concurrencyBar(),
              _summary(all, cross),
            ],
            Expanded(
              child: tasks.isEmpty
                  ? EmptyPanel(
                      filter == 0
                          ? '暂无上传任务'
                          : '暂无${['', '进行中', '已完成', '待处理'][filter]}任务',
                      filter == 0
                          ? '在网盘文件列表中选择「上传文件」或「上传文件夹」\n离开页面后，上传仍会继续'
                          : '切换其他分类查看上传记录',
                      icon: CupertinoIcons.cloud_upload,
                    )
                  : ListView.builder(
                      key: const PageStorageKey('uploads'),
                      padding: EdgeInsets.only(
                        bottom: 20 + MediaQuery.paddingOf(context).bottom,
                      ),
                      itemCount: tasks.length,
                      findChildIndexCallback: (key) => indices[key],
                      itemBuilder: (context, index) =>
                          tasks[index].upload != null
                          ? _task(tasks[index].upload!)
                          : CrossTransferRow(
                              widget.services,
                              tasks[index].cross!,
                              key: ValueKey(tasks[index].cross!.id),
                              active: widget.active && foreground,
                              enabled: !continuing && !_batching,
                              selecting: _selecting,
                              selected: _selected.contains(
                                _crossKey(tasks[index].cross!.id),
                              ),
                              onToggleSelection: () => _toggleTasks([
                                _crossKey(tasks[index].cross!.id),
                              ]),
                              onExitSelection: _exitSelection,
                              onDelete: () => _confirmDelete([
                                _crossKey(tasks[index].cross!.id),
                              ]),
                              onBusyChanged: (busy) {
                                if (!mounted) return;
                                setState(() {
                                  final id = tasks[index].cross!.id;
                                  if (busy) {
                                    busyCrossIds.add(id);
                                  } else {
                                    busyCrossIds.remove(id);
                                  }
                                });
                              },
                            ),
                    ),
            ),
            if (_selecting) _selectionActions(),
          ],
        ),
      );
    },
  );

  Widget _concurrencyBar() {
    final concurrent = widget.services.settings.crossTransferConcurrent;
    final options = {1, 2, 3, 5, 8, concurrent}.toList()..sort();
    final sort = ListSort.parse(widget.services.store.data['uploadSort']);
    return Container(
      key: const Key('cross-transfer-concurrency-setting'),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: border(context), width: .5)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        children: [
          Text(
            '同时处理数：',
            style: TextStyle(fontSize: 12, color: secondary(context)),
          ),
          DropdownButton<int>(
            key: const Key('cross-transfer-concurrency'),
            value: concurrent,
            underline: const SizedBox.shrink(),
            isDense: true,
            padding: const EdgeInsets.symmetric(vertical: 7),
            iconSize: 16,
            iconEnabledColor: accent,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(fontSize: 13, color: accent),
            items: [
              for (final value in options)
                DropdownMenuItem(value: value, child: Text('$value')),
              const DropdownMenuItem(value: 0, child: Text('自定义…')),
            ],
            selectedItemBuilder: (context) =>
                List.generate(options.length + 1, (_) => Text('$concurrent')),
            onChanged: (value) {
              if (value == 0) {
                editCrossTransferConcurrency(context, widget.services);
              } else if (value != null) {
                busy(
                  context,
                  () => widget.services.updateSettings({
                    'crossTransferConcurrent': value,
                  }),
                );
              }
            },
          ),
          ListSortMenu(
            key: const Key('upload-sort'),
            sort: sort,
            onChanged: _changeSort,
          ),
          if (widget.services.uploads.tasks.isNotEmpty ||
              widget.services.rapidTransfers.tasks.isNotEmpty)
            TextButton.icon(
              key: const Key('uploads-multi-select'),
              onPressed: _batching ? null : _beginSelection,
              icon: const Icon(CupertinoIcons.checkmark_circle, size: 16),
              label: const Text('多选'),
              style: TextButton.styleFrom(
                foregroundColor: accent,
                minimumSize: const Size(0, 36),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                textStyle: Theme.of(
                  context,
                ).textTheme.labelLarge?.copyWith(fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  void _changeSort(ListSort value) {
    widget.services.store.put('uploadSort', value.value).catchError((Object _) {
      if (mounted) message(context, '排序方式保存失败，请重试');
    });
  }

  Widget _selectionBar(List<_UploadListEntry> tasks) {
    final keys = tasks.map(_entryKey).toList(growable: false);
    final allSelected = keys.isNotEmpty && keys.every(_selected.contains);
    return Container(
      key: const Key('uploads-selection-bar'),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: .04),
        border: Border(bottom: BorderSide(color: border(context), width: .5)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: '退出多选',
            onPressed: _batching ? null : _exitSelection,
            style: IconButton.styleFrom(
              minimumSize: const Size(36, 36),
              foregroundColor: secondary(context),
            ),
            icon: const Icon(CupertinoIcons.xmark, size: 18),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              '已选 ${_selected.length} 项',
              key: const Key('uploads-selected-count'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
          TextButton(
            key: const Key('uploads-select-all'),
            onPressed: _batching || keys.isEmpty
                ? null
                : () => setState(() {
                    _selected.clear();
                    if (!allSelected) _selected.addAll(keys);
                    _selectionNotice = null;
                  }),
            child: Text(allSelected ? '取消全选' : '全选'),
          ),
        ],
      ),
    );
  }

  Widget _selectionActions() {
    final selected = _selected.length;
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Material(
            key: const Key('uploads-selection-actions'),
            color: Theme.of(context).colorScheme.surface,
            elevation: 2,
            shadowColor: Colors.black.withValues(alpha: .12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: border(context).withValues(alpha: .6)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_selectionNotice != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 10),
                      child: Text(
                        _selectionNotice!,
                        key: const Key('uploads-selection-notice'),
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  TextButton(
                    key: const Key('uploads-batch-delete'),
                    onPressed: _batching || selected == 0
                        ? null
                        : _deleteSelectedDialog,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 12,
                      ),
                      foregroundColor: colors.error,
                      backgroundColor: colors.error.withValues(alpha: .08),
                      disabledForegroundColor: colors.onSurface.withValues(
                        alpha: .3,
                      ),
                      disabledBackgroundColor: fill(context),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.standard,
                      textStyle: Theme.of(context).textTheme.labelLarge
                          ?.copyWith(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    child: const Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        Icon(CupertinoIcons.trash, size: 18),
                        Text('删除所选'),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _summary(List<UploadTask> all, List<RapidTransferTask> cross) {
    final active =
        all.where((t) => t.active).length + cross.where((t) => t.active).length;
    final pending =
        all.where((t) => t.status == UploadStatus.pending).length +
        cross.where((t) => t.status == RapidTaskStatus.pending).length;
    final speed =
        all
            .where(
              (t) =>
                  t.status == UploadStatus.running &&
                  t.phase == UploadPhase.uploading,
            )
            .fold<int>(0, (n, t) => n + t.speed) +
        cross
            .where(
              (t) =>
                  t.active &&
                  t.entries.any(
                    (e) =>
                        e.status == RapidEntryStatus.downloading ||
                        e.status == RapidEntryStatus.uploading,
                  ),
            )
            .fold<int>(0, (n, t) => n + t.speed);
    final canContinue =
        all.any((t) => t.canRetry) || cross.any((t) => t.canRetry);
    final summary = Row(
      children: [
        Expanded(
          child: Text(
            active > 0
                ? '传输 ${active - pending} · 等待 $pending'
                : all.any((t) => t.isFolder) || cross.isNotEmpty
                ? '共 ${all.length + cross.length} 个任务'
                : '共 ${all.length} 个文件',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: secondary(context)),
          ),
        ),
        if (active > 0) ...[
          const SizedBox(width: 8),
          Icon(
            cross.any((t) => t.active)
                ? CupertinoIcons.arrow_up_arrow_down
                : CupertinoIcons.arrow_up,
            size: 12,
            color: accent,
          ),
          const SizedBox(width: 4),
          Text(
            speed > 0 ? '${formatBytes(speed)}/s' : '准备中',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: accent,
              fontFeatures: const [ui.FontFeature.tabularFigures()],
            ),
          ),
        ],
      ],
    );
    final button = TextButton.icon(
      key: const ValueKey('upload-continue-all'),
      onPressed: continuing || busyIds.isNotEmpty || busyCrossIds.isNotEmpty
          ? null
          : _continueAll,
      icon: const Icon(CupertinoIcons.play_fill, size: 13),
      label: Text(continuing ? '正在继续…' : '一键继续'),
      style: TextButton.styleFrom(
        foregroundColor: accent,
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        textStyle: Theme.of(
          context,
        ).textTheme.labelLarge?.copyWith(fontSize: 12),
      ),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      decoration: BoxDecoration(
        border: Border.symmetric(
          horizontal: BorderSide(color: border(context), width: .5),
        ),
      ),
      child: !canContinue && !continuing
          ? summary
          : LayoutBuilder(
              builder: (context, constraints) =>
                  constraints.maxWidth < 340 ||
                      MediaQuery.textScalerOf(context).scale(12) > 16
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [summary, const SizedBox(height: 4), button],
                    )
                  : Row(
                      children: [
                        Expanded(child: summary),
                        const SizedBox(width: 12),
                        button,
                      ],
                    ),
            ),
    );
  }

  Widget _task(UploadTask t) {
    return AppContextMenu<String>(
      key: ValueKey(t.id),
      enabled: !busyIds.contains(t.id) && !_batching,
      identity: (
        t.id,
        _selected.contains(_uploadKey(t.id))
            ? (_selected.toList()..sort()).join('\u0000')
            : '',
      ),
      actions: () {
        final task = widget.services.uploads.task(t.id);
        if (task == null || continuing || _batching || busyIds.contains(t.id)) {
          return [];
        }
        if (_selecting) {
          return [
            AppMenuAction(
              value: 'select',
              label: _selected.contains(_uploadKey(t.id)) ? '取消选择此项' : '选择此项',
              icon: CupertinoIcons.checkmark_circle,
            ),
            const AppMenuAction(
              value: 'exit-selection',
              label: '退出多选',
              icon: CupertinoIcons.xmark_circle,
            ),
          ];
        }
        return [
          const AppMenuAction(
            value: 'details',
            label: '任务详情',
            icon: CupertinoIcons.info_circle,
          ),
          const AppMenuAction(
            value: 'folder',
            label: '打开目标目录',
            icon: CupertinoIcons.folder_open,
          ),
          const AppMenuAction(
            value: 'copy-name',
            label: '复制文件名',
            icon: CupertinoIcons.doc_on_doc,
          ),
          if (task.active)
            const AppMenuAction(
              value: 'cancel',
              label: '取消上传',
              icon: CupertinoIcons.stop_circle,
              destructive: true,
            )
          else if (task.canRetry)
            AppMenuAction(
              value: 'retry',
              label: task.isFolder ? '继续上传' : '重新上传',
              icon: CupertinoIcons.arrow_clockwise,
            ),
          const AppMenuAction(
            value: 'select',
            label: '选择此项',
            icon: CupertinoIcons.checkmark_circle,
          ),
          AppMenuAction(
            value: 'remove',
            label: task.active ? '删除任务' : '删除记录',
            icon: CupertinoIcons.trash,
            destructive: true,
          ),
        ];
      },
      onSelected: (selected) => _taskAction(t.id, selected),
      child: _taskContent(t),
    );
  }

  Widget _taskContent(UploadTask t) {
    final manager = widget.services.uploads;
    final locked = continuing || _batching || busyIds.contains(t.id);
    final tint = _tint(t);
    return TransferTaskRow(
      key: ValueKey(t.id),
      rowKey: ValueKey('upload-row-${t.id}'),
      name: t.name,
      directory: t.isFolder,
      onTap: _batching
          ? null
          : () =>
                _selecting ? _toggleTasks([_uploadKey(t.id)]) : _details(t.id),
      onLongPress: _batching ? null : () => _toggleTasks([_uploadKey(t.id)]),
      leading: _selecting
          ? SizedBox(
              width: 32,
              child: Checkbox(
                key: ValueKey('upload-select-${t.id}'),
                semanticLabel: '选择 ${t.name}',
                value: _selected.contains(_uploadKey(t.id)),
                onChanged: _batching
                    ? null
                    : (_) => _toggleTasks([_uploadKey(t.id)]),
              ),
            )
          : null,
      platformMark: PlatformMark(platform: t.session.platform, size: 14),
      subtitle: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: t.stage,
              style: TextStyle(color: tint),
            ),
            TextSpan(text: ' · ${_amount(t)}'),
            if (t.active && t.phase == UploadPhase.uploading && t.speed > 0)
              TextSpan(
                text: ' · ${formatBytes(t.speed)}/s',
                style: TextStyle(color: accent),
              ),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          color: secondary(context),
          fontFeatures: const [ui.FontFeature.tabularFigures()],
        ),
      ),
      progress: TransferProgress.upload(
        t,
        compact: true,
        enabled:
            widget.active &&
            foreground &&
            ModalRoute.of(context)?.isCurrent != false,
      ),
      trailing: _selecting
          ? const SizedBox.shrink()
          : TransferActionButton(
              key: ValueKey('upload-action-${t.id}'),
              color: t.active || t.canRetry ? accent : const Color(0xff30b866),
              icon: t.active
                  ? CupertinoIcons.stop
                  : t.canRetry
                  ? CupertinoIcons.arrow_clockwise
                  : CupertinoIcons.folder,
              label: t.active
                  ? '取消上传'
                  : t.canRetry
                  ? t.isFolder
                        ? '继续上传'
                        : '重新上传'
                  : '打开目标目录：${t.folderName}',
              onPressed: locked
                  ? null
                  : () {
                      if (t.active) {
                        cancel(t);
                      } else if (t.canRetry) {
                        action(t, () => manager.retry(t.id));
                      } else {
                        action(t, () => openFolder(t));
                      }
                    },
            ),
    );
  }

  Future<void> _details(String id) async {
    if (detailsOpen) return;
    detailsOpen = true;
    String? selected;
    try {
      selected = await showModalBottomSheet<String>(
        context: context,
        // Keep the full-screen root overlay despite the tab's embedded
        // navigator (folder browsing), so sheet sizing stays unchanged.
        useRootNavigator: true,
        showDragHandle: true,
        isScrollControlled: true,
        constraints: const BoxConstraints(maxWidth: 640),
        builder: (context) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .82,
            ),
            child: AnimatedBuilder(
              animation: widget.services.uploads,
              builder: (context, _) {
                final task = widget.services.uploads.task(id);
                if (task == null) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('这条上传记录已移除'),
                  );
                }
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          FileGlyph(
                            task.name,
                            directory: task.isFolder,
                            size: 34,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              task.name,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Text(
                        '${task.stage} · ${_amount(task)}',
                        style: TextStyle(color: _tint(task), fontSize: 13),
                      ),
                      TransferProgress.upload(task, enabled: foreground),
                      const SizedBox(height: 16),
                      _detailLine(
                        context,
                        '上传账号',
                        '${task.session.platform.shortName} · ${task.accountName}',
                      ),
                      _detailLine(context, '目标目录', task.folderName),
                      if (task.isFolder && task.folder!.currentItem.isNotEmpty)
                        _detailLine(context, '当前文件', task.folder!.currentItem),
                      _detailLine(context, '创建时间', formatDate(task.createdAt)),
                      if (task.error.isNotEmpty)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(top: 12),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: _tint(task).withValues(alpha: .07),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: SelectableText(
                            task.error,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.5,
                              color: _tint(task),
                            ),
                          ),
                        ),
                      const SizedBox(height: 16),
                      const Divider(height: 1),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(CupertinoIcons.folder, color: accent),
                        title: const Text('打开目标目录'),
                        onTap: () => Navigator.pop(context, 'folder'),
                      ),
                      if (task.active) ...[
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            CupertinoIcons.stop_circle,
                            color: Colors.red,
                          ),
                          title: const Text('取消上传'),
                          subtitle: Text(
                            task.isFolder ? '已完成的文件保留，可继续未完成文件' : '重新上传会从头开始',
                          ),
                          onTap: () => Navigator.pop(context, 'cancel'),
                        ),
                        ListTile(
                          key: const Key('uploads-remove-active'),
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            CupertinoIcons.trash,
                            color: Colors.red,
                          ),
                          title: const Text('删除任务'),
                          subtitle: const Text('停止上传并移除记录，保留网盘中的文件'),
                          onTap: () => Navigator.pop(context, 'remove'),
                        ),
                      ] else ...[
                        if (task.canRetry)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              CupertinoIcons.arrow_clockwise,
                              color: accent,
                            ),
                            title: Text(task.isFolder ? '继续上传' : '重新上传'),
                            onTap: () => Navigator.pop(context, 'retry'),
                          ),
                        ListTile(
                          key: const Key('uploads-remove-record'),
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            CupertinoIcons.trash,
                            color: Colors.red,
                          ),
                          title: const Text('删除记录'),
                          subtitle: const Text('保留网盘中的文件'),
                          onTap: () => Navigator.pop(context, 'remove'),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
    } finally {
      detailsOpen = false;
    }
    if (!mounted || selected == null) return;
    await _taskAction(id, selected);
  }

  Future<void> _taskAction(String id, String selected) async {
    if (!mounted || busyIds.contains(id)) return;
    if (selected == 'exit-selection') {
      _exitSelection();
      return;
    }
    if (selected == 'select') {
      _toggleTasks([_uploadKey(id)]);
      return;
    }
    final task = widget.services.uploads.task(id);
    if (task == null) return;
    switch (selected) {
      case 'details':
        await _details(id);
      case 'copy-name':
        await widget.services.copyText(task.name);
        if (mounted) message(context, '文件名已复制');
      case 'folder':
        await action(task, () => openFolder(task));
      case 'cancel':
        if (task.active) await cancel(task);
      case 'retry':
        if (task.canRetry) {
          await action(task, () => widget.services.uploads.retry(id));
        }
      case 'remove':
        if (task.active) {
          await _confirmDelete([_uploadKey(id)]);
        } else {
          await action(task, () => widget.services.uploads.remove(id));
        }
    }
  }

  Widget _detailLine(
    BuildContext context,
    String label,
    String value,
  ) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: secondary(context))),
        const SizedBox(width: 18),
        Expanded(
          child: Text(value, style: const TextStyle(fontSize: 12, height: 1.5)),
        ),
      ],
    ),
  );
}
