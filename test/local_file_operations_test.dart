import 'dart:io';

import 'package:asterlink/core/json.dart';
import 'package:asterlink/data/local_file_operations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp, root;
  late LocalFileOperations ops;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('asterlink-file-ops-');
    root = await Directory(p.join(temp.path, 'downloads')).create();
    ops = LocalFileOperations(root.path);
  });
  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  Future<File> file(String relative, [String text = 'x']) async {
    final result = File(p.join(root.path, relative));
    await result.parent.create(recursive: true);
    await result.writeAsString(text);
    return result;
  }

  test(
    'validates single file-name components without silently rewriting them',
    () {
      expect(validateLocalFileName('notes.txt'), isNull);
      for (final bad in [
        '',
        ' ',
        'a/b',
        r'a\b',
        '..',
        '.',
        '.hidden',
        'a\x00b',
      ]) {
        expect(validateLocalFileName(bad), isNotNull, reason: bad);
      }
      expect(localFilesImportName('.hidden'), startsWith('_'));
      expect(localFilesImportName('a/b'), 'a_b');
    },
  );

  test(
    'creates a folder, rejects duplicates and keeps the root protected',
    () async {
      final directory = Directory(await ops.createFolder(root.path, 'docs'));
      expect(directory.existsSync(), isTrue);
      await expectLater(
        ops.createFolder(root.path, 'docs'),
        throwsA(isA<AppException>()),
      );
      await expectLater(
        ops.createFolder(temp.path, 'outside'),
        throwsA(isA<AppException>()),
      );
      await expectLater(
        ops.rename(root.path, 'renamed'),
        throwsA(isA<AppException>()),
      );
      await expectLater(ops.delete(root.path), throwsA(isA<AppException>()));
    },
  );

  test(
    'renames files and folders, and refuses an existing destination',
    () async {
      final old = await file('a.txt');
      final renamed = await ops.rename(old.path, 'b.txt');
      expect(renamed, p.join(root.path, 'b.txt'));
      expect(old.existsSync(), isFalse);
      expect(File(renamed).readAsStringSync(), 'x');

      await file('other.txt');
      await expectLater(
        ops.rename(renamed, 'other.txt'),
        throwsA(isA<AppException>()),
      );
      await expectLater(
        ops.rename(renamed, '../outside.txt'),
        throwsA(isA<AppException>()),
      );

      await Directory(p.join(root.path, 'docs')).create();
      final moved = await ops.rename(p.join(root.path, 'docs'), 'docs2');
      expect(Directory(moved).existsSync(), isTrue);
    },
  );

  test(
    'moves files between folders but not into itself or the same folder',
    () async {
      final source = await file('one/a.txt', 'moved');
      await Directory(p.join(root.path, 'two')).create();
      final target = await ops.move(source.path, p.join(root.path, 'two'));
      expect(target, p.join(root.path, 'two', 'a.txt'));
      expect(File(target).readAsStringSync(), 'moved');

      await expectLater(
        ops.move(target, p.join(root.path, 'two')),
        throwsA(isA<AppException>()),
      );
      await Directory(p.join(root.path, 'one', 'child')).create();
      await expectLater(
        ops.move(p.join(root.path, 'one'), p.join(root.path, 'one', 'child')),
        throwsA(isA<AppException>()),
      );
      await expectLater(
        ops.move(p.join(root.path, 'one'), temp.path),
        throwsA(isA<AppException>()),
      );

      await file('two/a.txt');
      await file('one2/a.txt');
      await expectLater(
        ops.move(p.join(root.path, 'one2', 'a.txt'), p.join(root.path, 'two')),
        throwsA(isA<AppException>()),
      );
    },
  );

  test(
    'deletes files and folders recursively, but never symlinks or the root',
    () async {
      await file('one/a.txt');
      await ops.delete(p.join(root.path, 'one'));
      expect(Directory(p.join(root.path, 'one')).existsSync(), isFalse);

      final link = Link(p.join(root.path, 'link'));
      await link.create(temp.path, recursive: false);
      await expectLater(ops.delete(link.path), throwsA(isA<AppException>()));
      expect(link.existsSync(), isTrue);
    },
  );

  test(
    'imports by copy, handles conflicts and clears temporary files',
    () async {
      final source = File(p.join(temp.path, 'source.txt'));
      await source.writeAsString('new');
      await file('existing.txt', 'old');

      await expectLater(
        ops.importFile(source.path, root.path, name: 'existing.txt'),
        throwsA(isA<AppException>()),
      );
      expect(File(p.join(root.path, 'existing.txt')).readAsStringSync(), 'old');

      await ops.importFile(
        source.path,
        root.path,
        name: 'existing.txt',
        replace: true,
      );
      expect(File(p.join(root.path, 'existing.txt')).readAsStringSync(), 'new');
      expect(source.readAsStringSync(), 'new');
      expect(
        root.listSync().where(
          (entry) => p.basename(entry.path).contains('.import'),
        ),
        isEmpty,
      );

      expect(
        await ops.availableName(root.path, 'existing.txt'),
        'existing (2).txt',
      );
    },
  );
}
