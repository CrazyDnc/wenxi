import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../archive/archive_queue.dart';
import '../archive/archive_preview.dart';
import 'common.dart';

/// Lists one local archive, asks for its password and adds the extraction to
/// the shared [ArchiveQueue]. The dialog closes as soon as the task is queued;
/// progress, cancel and retry live in the queue's task sheet.
class ArchiveExtractDialog extends StatefulWidget {
  const ArchiveExtractDialog({
    super.key,
    required this.archivePath,
    required this.parentDirectory,
    required this.folderName,
    required this.queue,
  });

  final String archivePath;

  /// The new `<folderName>/` is created inside this directory.
  final String parentDirectory;
  final String folderName;
  final ArchiveQueue queue;

  @override
  State<ArchiveExtractDialog> createState() => _ArchiveExtractDialogState();
}

enum _Stage { loading, ready, failed }

class _ArchiveExtractDialogState extends State<ArchiveExtractDialog> {
  _Stage _stage = _Stage.loading;
  String _formatLabel = '';
  int _fileCount = 0;
  int _totalBytes = 0;
  bool _encrypted = false;
  String? _inspectError;
  String? _formError;
  final _password = TextEditingController();
  bool _passwordVisible = false;

  @override
  void initState() {
    super.initState();
    unawaited(_inspect());
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _inspect() async {
    try {
      final preview = await inspectArchive(widget.archivePath);
      if (!mounted) return;
      setState(() {
        _formatLabel = preview.format.label;
        _fileCount = preview.fileCount;
        _totalBytes = preview.totalBytes;
        _encrypted = preview.encrypted;
        _stage = _Stage.ready;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _inspectError = errorText(error);
        _stage = _Stage.failed;
      });
    }
  }

  void _enqueue() {
    if (_stage != _Stage.ready) return;
    final password = _encrypted ? _password.text : '';
    if (_encrypted && password.isEmpty) {
      setState(() => _formError = '压缩包已加密，请输入密码');
      return;
    }
    widget.queue.addExtract(
      widget.archivePath,
      password: _encrypted ? password : null,
    );
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: _stage != _Stage.loading,
      child: AlertDialog(
        title: const Row(
          children: [
            Icon(CupertinoIcons.archivebox, size: 22),
            SizedBox(width: 8),
            Expanded(child: Text('解压压缩包')),
          ],
        ),
        content: SizedBox(
          width: 360,
          child: switch (_stage) {
            _Stage.loading => const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: CircularProgressIndicator()),
            ),
            _Stage.failed => Text(_inspectError ?? '无法读取这个压缩包'),
            _Stage.ready => _buildReady(colors),
          },
        ),
        actions: switch (_stage) {
          _Stage.loading => const <Widget>[],
          _Stage.failed => [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
          _Stage.ready => [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(onPressed: _enqueue, child: const Text('开始解压')),
          ],
        },
      ),
    );
  }

  Widget _buildReady(ColorScheme colors) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          p.basename(widget.archivePath),
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        Text(
          '$_formatLabel · $_fileCount 个文件 · '
          '展开后 ${formatBytes(_totalBytes)}',
          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
        ),
        const SizedBox(height: 14),
        Text(
          '解压到',
          style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 4),
        SelectableText(
          p.join(widget.parentDirectory, widget.folderName),
          style: const TextStyle(fontSize: 13),
        ),
        if (_encrypted) ...[
          const SizedBox(height: 14),
          TextField(
            key: const Key('archive-password'),
            controller: _password,
            obscureText: !_passwordVisible,
            enableSuggestions: false,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: '密码',
              border: const OutlineInputBorder(),
              suffixIcon: secretVisibilitySuffix(
                key: const Key('archive-password-toggle'),
                visible: _passwordVisible,
                onPressed: () =>
                    setState(() => _passwordVisible = !_passwordVisible),
              ),
            ),
            onSubmitted: (_) => _enqueue(),
          ),
        ],
        if (_formError != null) ...[
          const SizedBox(height: 12),
          Text(
            _formError!,
            style: TextStyle(color: colors.error, fontSize: 13),
          ),
        ],
      ],
    );
  }
}
