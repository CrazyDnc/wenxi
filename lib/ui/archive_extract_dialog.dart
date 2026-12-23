import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../archive/archive_extractor.dart';
import '../archive/archive_format.dart';
import '../archive/archive_contents.dart';
import '../archive/archive_opener.dart';
import 'common.dart';

/// Lists one local archive, asks for a password when needed and runs the
/// extraction with byte/file progress. The heavy work happens inside
/// [ArchiveExtraction]'s worker isolate; this dialog only shows state.
class ArchiveExtractDialog extends StatefulWidget {
  const ArchiveExtractDialog({
    super.key,
    required this.archivePath,
    required this.parentDirectory,
    required this.folderName,
    this.freeBytes,
    this.onReveal,
  });

  final String archivePath;

  /// The new `<folderName>/` is created inside this directory.
  final String parentDirectory;
  final String folderName;
  final Future<int> Function(String path)? freeBytes;

  /// macOS only: reveal the finished directory in Finder.
  final Future<void> Function(String directory)? onReveal;

  @override
  State<ArchiveExtractDialog> createState() => _ArchiveExtractDialogState();
}

enum _Stage { loading, ready, extracting, done, failed }

class _ArchiveExtractDialogState extends State<ArchiveExtractDialog> {
  _Stage _stage = _Stage.loading;
  ArchiveFormat _format = ArchiveFormat.zip;
  int _fileCount = 0;
  int _totalBytes = 0;
  bool _encrypted = false;
  String? _inspectError;
  String? _formError;
  final _password = TextEditingController();
  ArchiveExtraction? _extraction;
  ArchiveExtractionProgress? _progress;
  ArchiveExtractionResult? _result;

  @override
  void initState() {
    super.initState();
    unawaited(_inspect());
  }

  @override
  void dispose() {
    _password.dispose();
    _extraction?.cancel();
    super.dispose();
  }

  Future<void> _inspect() async {
    ArchiveContents? reader;
    try {
      reader = await openArchiveContents(widget.archivePath);
      final format = reader.format;
      final fileCount = reader.entries
          .where((entry) => !entry.isDirectory)
          .length;
      final totalBytes = reader.totalUncompressedSize;
      final encrypted = reader.hasEncryptedEntries;
      if (!mounted) return;
      setState(() {
        _format = format;
        _fileCount = fileCount;
        _totalBytes = totalBytes;
        _encrypted = encrypted;
        _stage = _Stage.ready;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _inspectError = errorText(error);
        _stage = _Stage.failed;
      });
    } finally {
      await reader?.close();
    }
  }

  Future<void> _startExtraction() async {
    if (_stage == _Stage.extracting) return;
    final password = _password.text;
    if (_encrypted && password.isEmpty) {
      setState(() => _formError = '压缩包已加密，请输入密码');
      return;
    }
    setState(() {
      _formError = null;
      _stage = _Stage.extracting;
      _progress = ArchiveExtractionProgress(
        filesDone: 0,
        filesTotal: _fileCount,
        bytesDone: 0,
        bytesTotal: _totalBytes,
        currentName: '',
      );
    });

    try {
      final free = await widget.freeBytes?.call(widget.parentDirectory);
      if (!mounted) return;
      if (free != null && free >= 0 && free < _totalBytes + 16 * 1024 * 1024) {
        setState(() {
          _stage = _Stage.ready;
          _formError = '可用空间不足，需要约 ${formatBytes(_totalBytes)}';
        });
        return;
      }
    } catch (_) {
      // A failing free-space probe must not block extraction; write failures
      // still surface from the worker below.
    }

    final extraction = ArchiveExtraction(
      request: ArchiveExtractionRequest(
        archivePath: widget.archivePath,
        parentDirectory: widget.parentDirectory,
        folderName: widget.folderName,
        password: _encrypted ? password : null,
      ),
      onProgress: (progress) {
        if (mounted) setState(() => _progress = progress);
      },
    );
    _extraction = extraction;
    try {
      final result = await extraction.start();
      if (!mounted) return;
      setState(() {
        _result = result;
        _stage = _Stage.done;
        _extraction = null;
      });
    } on ArchiveExtractionCancelled {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.ready;
        _progress = null;
        _extraction = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.ready;
        _progress = null;
        _extraction = null;
        _formError = errorText(error);
      });
    }
  }

  Future<void> _reveal(String directory) async {
    try {
      await widget.onReveal?.call(directory);
    } catch (error) {
      if (mounted) message(context, errorText(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: _stage != _Stage.extracting,
      child: AlertDialog(
        title: Row(
          children: [
            const Icon(CupertinoIcons.archivebox, size: 22),
            const SizedBox(width: 8),
            const Expanded(child: Text('解压压缩包')),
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
            _Stage.extracting => _buildExtracting(colors),
            _Stage.done => _buildDone(colors),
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
            FilledButton(
              onPressed: _startExtraction,
              child: const Text('开始解压'),
            ),
          ],
          _Stage.extracting => [
            TextButton(onPressed: _extraction?.cancel, child: const Text('取消')),
          ],
          _Stage.done => [
            if (widget.onReveal != null)
              TextButton(
                onPressed: () => _reveal(_result!.directory),
                child: const Text('打开所在文件夹'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('完成'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, _result!.directory),
              child: const Text('查看文件'),
            ),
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
          '${_format.label} · $_fileCount 个文件 · 展开后 ${formatBytes(_totalBytes)}',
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
            obscureText: true,
            enabled: _stage == _Stage.ready,
            decoration: const InputDecoration(
              labelText: '密码',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => _startExtraction(),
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

  Widget _buildExtracting(ColorScheme colors) {
    final progress = _progress;
    final bytesTotal = progress?.bytesTotal ?? 0;
    final value = bytesTotal > 0
        ? (progress!.bytesDone / bytesTotal).clamp(0.0, 1.0)
        : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(value: value),
        const SizedBox(height: 12),
        Text(
          progress == null
              ? '正在准备…'
              : '正在解压 ${progress.filesDone}/${progress.filesTotal} · '
                    '${formatBytes(progress.bytesDone)} / ${formatBytes(progress.bytesTotal)}',
          style: const TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 4),
        Text(
          progress?.currentName ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
        ),
      ],
    );
  }

  Widget _buildDone(ColorScheme colors) {
    final result = _result!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '已解压 ${result.files} 个文件',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        SelectableText(result.directory, style: const TextStyle(fontSize: 13)),
        if (result.skipped > 0) ...[
          const SizedBox(height: 10),
          Text(
            '已跳过 ${result.skipped} 个不安全的条目（路径异常或符号链接）。',
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
          ),
        ],
      ],
    );
  }
}
