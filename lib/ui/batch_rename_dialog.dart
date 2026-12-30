import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

enum BatchRenameMode { sequence, replace, affix }

class BatchRenameEntry {
  const BatchRenameEntry({required this.name, required this.isDirectory});

  final String name;
  final bool isDirectory;
}

/// Shared batch-rename dialog for cloud files and local files.
///
/// The caller supplies the name validator so each file system can reject its
/// own illegal characters before anything is sent to a provider.
class BatchRenameDialog extends StatefulWidget {
  const BatchRenameDialog({
    super.key,
    required this.entries,
    required this.existingNames,
    required this.validateName,
  });

  final List<BatchRenameEntry> entries;
  final Set<String> existingNames;
  final String? Function(String name) validateName;

  @override
  State<BatchRenameDialog> createState() => _BatchRenameDialogState();
}

class _BatchRenamePlan {
  const _BatchRenamePlan(this.name, this.error);

  final String name;
  final String? error;
}

class _BatchRenameDialogState extends State<BatchRenameDialog> {
  BatchRenameMode _mode = BatchRenameMode.sequence;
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

  String _extensionOf(BatchRenameEntry entry) =>
      entry.isDirectory ? '' : p.extension(entry.name);

  List<_BatchRenamePlan> _plans() {
    final entries = widget.entries;
    String? modeError;
    final candidates = <String>[];
    switch (_mode) {
      case BatchRenameMode.sequence:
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
      case BatchRenameMode.replace:
        final needle = _find.text;
        if (needle.isEmpty) modeError = '请输入查找内容';
        for (final entry in entries) {
          candidates.add(
            modeError == null
                ? entry.name.replaceAll(needle, _replace.text)
                : '',
          );
        }
      case BatchRenameMode.affix:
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
      error ??= widget.validateName(candidate);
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
      case BatchRenameMode.sequence:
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
      case BatchRenameMode.replace:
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
      case BatchRenameMode.affix:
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
            SegmentedButton<BatchRenameMode>(
              segments: const [
                ButtonSegment(
                  value: BatchRenameMode.sequence,
                  label: Text('序号'),
                ),
                ButtonSegment(
                  value: BatchRenameMode.replace,
                  label: Text('替换'),
                ),
                ButtonSegment(value: BatchRenameMode.affix, label: Text('前后缀')),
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
