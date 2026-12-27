import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../app_services.dart';
import '../domain/settings.dart';
import 'common.dart';

Future<void> editDownloadConcurrency(
  BuildContext context,
  AppServices services,
) async {
  final value = await showDialog<int>(
    context: context,
    builder: (_) => _ConcurrencyDialog(
      services.settings.concurrent,
      title: '同时下载任务数',
      label: '同时下载的任务数',
      prefix: 'download-concurrency',
      maximum: AppSettings.maxConcurrentDownloads,
      note: '其余任务会排队等待。调低上限时，超出的进行中任务会暂停。',
    ),
  );
  if (value == null || !context.mounted) return;
  await busy(context, () => services.updateSettings({'concurrent': value}));
}

Future<void> editCrossTransferConcurrency(
  BuildContext context,
  AppServices services,
) async {
  final value = await showDialog<int>(
    context: context,
    builder: (_) => _ConcurrencyDialog(
      services.settings.crossTransferConcurrent,
      title: '同时处理数',
      label: '同时上传或跨盘传输的文件数',
      prefix: 'cross-transfer-concurrency',
      maximum: AppSettings.maxConcurrentCrossTransfers,
      note: '普通上传、文件夹上传和跨盘传输共用此文件数上限。其余文件排队等待；调低上限后，已开始的文件继续完成。',
    ),
  );
  if (value == null || !context.mounted) return;
  await busy(
    context,
    () => services.updateSettings({'crossTransferConcurrent': value}),
  );
}

Future<void> editArchiveConcurrency(
  BuildContext context,
  AppServices services,
) async {
  final value = await showDialog<int>(
    context: context,
    builder: (_) => _ConcurrencyDialog(
      services.settings.archiveConcurrent,
      title: '同时解压/压缩任务数',
      label: '同时解压或压缩的任务数',
      prefix: 'archive-concurrency',
      maximum: AppSettings.maxArchiveConcurrency,
      chips: const [1, 2, 3, 4, 5, 6, 8],
      note: '文件页的解压与压缩任务按此数量并行，其余自动排队。调低上限后，已开始的任务继续完成。',
    ),
  );
  if (value == null || !context.mounted) return;
  await busy(
    context,
    () => services.updateSettings({'archiveConcurrent': value}),
  );
}

class _ConcurrencyDialog extends StatefulWidget {
  const _ConcurrencyDialog(
    this.initial, {
    required this.title,
    required this.label,
    required this.prefix,
    required this.maximum,
    required this.note,
    this.chips = const [1, 2, 3, 5, 8, 16, 32],
  });
  final int initial;
  final String title, label, prefix, note;
  final int maximum;
  final List<int> chips;

  @override
  State<_ConcurrencyDialog> createState() => _ConcurrencyDialogState();
}

class _ConcurrencyDialogState extends State<_ConcurrencyDialog> {
  late final input = TextEditingController(text: '${widget.initial}');
  String? error;
  int get maximum => widget.maximum;
  String get prefix => widget.prefix;

  void _submit() {
    final value = int.tryParse(input.text.trim());
    if (value == null || value < 1 || value > maximum) {
      setState(() => error = '请输入 1–$maximum 之间的整数');
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 400,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: Key('$prefix-input'),
              controller: input,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText: widget.label,
                hintText: '1–$maximum',
                suffixText: '个',
                errorText: error,
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final value in widget.chips)
                  if (value <= maximum)
                    ActionChip(
                      label: Text('$value'),
                      onPressed: () {
                        input.text = '$value';
                        setState(() => error = null);
                      },
                    ),
              ],
            ),
            const SizedBox(height: 12),
            Text(widget.note),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        key: Key('$prefix-save'),
        onPressed: _submit,
        child: const Text('保存'),
      ),
    ],
  );
}
