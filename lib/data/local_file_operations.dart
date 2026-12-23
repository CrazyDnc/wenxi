import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/json.dart';

/// Validates a user-entered single file-name component.
///
/// Returns null when [name] is acceptable, otherwise a short message that can
/// be shown in the rename / new-folder dialog. Characters that would change the
/// path structure are rejected rather than silently replaced.
String? validateLocalFileName(String name) {
  if (name.isEmpty) return '名称不能为空';
  if (name.trim() != name) return '名称首尾不能有空格';
  if (name == '.' || name == '..') return '名称不能是 . 或 ..';
  if (name.startsWith('.')) return '名称不能以 . 开头';
  if (name.contains('/') || name.contains('\\') || name.contains('\x00')) {
    return '名称不能包含路径分隔符';
  }
  if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) return '名称包含不可用字符';
  if (name.length > 180) return '名称过长';
  return null;
}

/// Turns a picker-provided file name into a name this page can show and use.
String localFilesImportName(String raw) {
  var name = raw.trim();
  name = name.replaceAll(RegExp(r'[\x00-\x1f\x7f/\\]'), '_');
  if (name.startsWith('.')) name = '_$name';
  if (name.isEmpty || name == '.' || name == '..') name = '导入文件';
  if (name.length > 180) {
    final extension = p.extension(name);
    final keep = extension.length < 24 ? extension : '';
    name = '${name.substring(0, 170 - keep.length)}$keep';
  }
  return name;
}

/// Local file mutation backed by dart:io, restricted to one app-managed root.
///
/// The page already hides symbolic links; every method checks the path again
/// so a stale row cannot delete or move something outside the allowed folder.
class LocalFileOperations {
  LocalFileOperations(String rootPath)
    : root = p.normalize(p.absolute(rootPath));

  final String root;

  String _inside(String path) {
    final absolute = p.normalize(p.absolute(path));
    if (!p.equals(root, absolute) && !p.isWithin(root, absolute)) {
      throw const AppException('路径超出可操作目录');
    }
    return absolute;
  }

  void _notRoot(String absolute) {
    if (p.equals(root, absolute)) {
      throw const AppException('不能操作根目录本身');
    }
  }

  Future<FileSystemEntityType> _type(String path) =>
      FileSystemEntity.type(path, followLinks: false);

  /// Picks `name`, `name (2)`, `name (3)` … until it is unused in [directory].
  Future<String> availableName(String directory, String name) async {
    final parent = _inside(directory);
    final extension = p.extension(name);
    final base = extension.isEmpty
        ? name
        : name.substring(0, name.length - extension.length);
    for (var index = 1; index < 10000; index++) {
      final candidate = index == 1 ? name : '$base ($index)$extension';
      if (await _type(p.join(parent, candidate)) ==
          FileSystemEntityType.notFound) {
        return candidate;
      }
    }
    throw const AppException('同名文件过多，请更换名称');
  }

  Future<String> createFolder(String parentPath, String name) async {
    final parent = _inside(parentPath);
    final error = validateLocalFileName(name);
    if (error != null) throw AppException(error);
    final target = p.join(parent, name);
    final type = await _type(target);
    if (type != FileSystemEntityType.notFound) {
      throw AppException(
        type == FileSystemEntityType.directory ? '同名文件夹已存在' : '同名文件已存在',
      );
    }
    await Directory(target).create();
    return target;
  }

  /// Copies [sourcePath] into [directory] as a new file.
  ///
  /// With [replace] the existing file is replaced only after the complete copy
  /// has been written to a hidden temporary file in the same directory.
  Future<String> importFile(
    String sourcePath,
    String directory, {
    String? name,
    bool replace = false,
  }) async {
    final parent = _inside(directory);
    if (await _type(parent) != FileSystemEntityType.directory) {
      throw const AppException('目标文件夹不存在');
    }
    final source = File(sourcePath);
    if (!await source.exists()) throw const AppException('要导入的文件不存在');
    final targetName = localFilesImportName(name ?? p.basename(sourcePath));
    final error = validateLocalFileName(targetName);
    if (error != null) throw AppException(error);
    final target = p.join(parent, targetName);
    final existing = await _type(target);
    if (existing != FileSystemEntityType.notFound) {
      if (!replace) throw const AppException('同名文件已存在');
      if (existing == FileSystemEntityType.directory) {
        throw const AppException('目标位置已有同名文件夹');
      }
    }
    final temp = File(
      p.join(
        parent,
        '.asterlink-import-${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 32)}.part',
      ),
    );
    IOSink? sink;
    try {
      sink = temp.openWrite();
      await sink.addStream(source.openRead());
      await sink.flush();
      await sink.close();
      sink = null;
      if (existing != FileSystemEntityType.notFound) {
        await File(target).delete();
      }
      await temp.rename(target);
      return target;
    } catch (error) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
      if (error is AppException) rethrow;
      throw const AppException('导入文件失败，请检查剩余空间和文件权限');
    }
  }

  Future<String> rename(String path, String newName) async {
    final source = _inside(path);
    _notRoot(source);
    final error = validateLocalFileName(newName);
    if (error != null) throw AppException(error);
    final target = p.join(p.dirname(source), newName);
    if (p.equals(source, target)) return target;
    final type = await _type(source);
    if (type == FileSystemEntityType.notFound) {
      throw const AppException('文件不存在或已被移动');
    }
    if (type == FileSystemEntityType.link) {
      throw const AppException('不支持重命名符号链接');
    }
    if (await _type(target) != FileSystemEntityType.notFound) {
      throw const AppException('同名文件或文件夹已存在');
    }
    if (type == FileSystemEntityType.directory) {
      await Directory(source).rename(target);
    } else {
      await File(source).rename(target);
    }
    return target;
  }

  Future<String> move(String path, String destinationDirectory) async {
    final source = _inside(path);
    _notRoot(source);
    final destination = _inside(destinationDirectory);
    if (await _type(destination) != FileSystemEntityType.directory) {
      throw const AppException('目标文件夹不存在');
    }
    if (p.equals(p.dirname(source), destination)) {
      throw const AppException('文件已经在这个文件夹中');
    }
    final target = p.join(destination, p.basename(source));
    if (p.equals(source, target)) throw const AppException('文件已经在这个文件夹中');
    if (p.isWithin(source, destination)) {
      throw const AppException('不能移动到自身或其子目录');
    }
    final type = await _type(source);
    if (type == FileSystemEntityType.notFound) {
      throw const AppException('文件不存在或已被移动');
    }
    if (type == FileSystemEntityType.link) {
      throw const AppException('不支持移动符号链接');
    }
    if (await _type(target) != FileSystemEntityType.notFound) {
      throw const AppException('目标位置已有同名文件或文件夹');
    }
    if (type == FileSystemEntityType.directory) {
      await Directory(source).rename(target);
    } else {
      await File(source).rename(target);
    }
    return target;
  }

  Future<void> delete(String path) async {
    final absolute = _inside(path);
    _notRoot(absolute);
    final type = await _type(absolute);
    switch (type) {
      case FileSystemEntityType.notFound:
        throw const AppException('文件不存在或已被移动');
      case FileSystemEntityType.link:
        throw const AppException('不支持删除符号链接');
      case FileSystemEntityType.directory:
        await Directory(absolute).delete(recursive: true);
      default:
        await File(absolute).delete();
    }
  }
}
