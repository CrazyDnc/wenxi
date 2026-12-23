import 'dart:convert';
import 'dart:io';

import 'package:asterlink/archive/archive_errors.dart';
import 'package:asterlink/archive/archive_extractor.dart';
import 'package:asterlink/archive/archive_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'archive_test_support.dart';

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('asterlink-archive-extract-');
  });
  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  Future<String> write(String name, List<int> bytes) async {
    final file = File(p.join(temp.path, name));
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  ArchiveExtractionRequest request(
    String archivePath, {
    String folderName = 'photos',
    String? password,
  }) => ArchiveExtractionRequest(
    archivePath: archivePath,
    parentDirectory: temp.path,
    folderName: folderName,
    password: password,
  );

  test('extracts a dzip into a new folder and reports progress', () async {
    final archive = await write(
      'photos.dzip',
      testDzipBytes([
        ('a.txt', utf8.encode('alpha')),
        ('nested/b.txt', utf8.encode('beta')),
        ('empty/', <int>[]),
      ]),
    );
    final progress = <ArchiveExtractionProgress>[];
    final result = await runArchiveExtraction(
      request(archive),
      onProgress: progress.add,
      isCancelled: () => false,
    );
    expect(result.directory, p.join(temp.path, 'photos'));
    expect(result.files, 2);
    expect(result.skipped, 0);
    expect(result.bytes, 'alpha'.length + 'beta'.length);
    expect(
      await File(p.join(result.directory, 'a.txt')).readAsString(),
      'alpha',
    );
    expect(
      await File(p.join(result.directory, 'nested', 'b.txt')).readAsString(),
      'beta',
    );
    expect(await Directory(p.join(result.directory, 'empty')).exists(), isTrue);
    expect(progress, isNotEmpty);
    expect(progress.last.filesDone, 2);
    expect(progress.last.bytesDone, progress.last.bytesTotal);
    final leftovers = temp.listSync().where(
      (entity) => p.basename(entity.path).startsWith('.asterlink-archive-'),
    );
    expect(leftovers, isEmpty);
  });

  test('numbers a colliding folder instead of overwriting it', () async {
    final archive = await write(
      'photos.dzip',
      testDzipBytes([('a.txt', utf8.encode('alpha'))]),
    );
    final existing = Directory(p.join(temp.path, 'photos'));
    await existing.create();
    await File(p.join(existing.path, 'keep.txt')).writeAsString('keep');
    final result = await runArchiveExtraction(
      request(archive),
      onProgress: (_) {},
      isCancelled: () => false,
    );
    expect(result.directory, p.join(temp.path, 'photos (2)'));
    expect(
      await File(p.join(existing.path, 'keep.txt')).readAsString(),
      'keep',
    );
    expect(
      await File(p.join(result.directory, 'a.txt')).readAsString(),
      'alpha',
    );
  });

  test(
    'skips path-traversal entries and never writes outside the folder',
    () async {
      final archive = await write(
        'evil.dzip',
        testDzipBytes([
          ('../evil.txt', utf8.encode('evil')),
          ('ok.txt', utf8.encode('ok')),
        ]),
      );
      final result = await runArchiveExtraction(
        request(archive),
        onProgress: (_) {},
        isCancelled: () => false,
      );
      expect(result.files, 1);
      expect(result.skipped, 1);
      expect(await File(p.join(result.directory, 'ok.txt')).exists(), isTrue);
      expect(
        await File(p.join(temp.parent.path, 'evil.txt')).exists(),
        isFalse,
      );
      expect(await File(p.join(temp.path, 'evil.txt')).exists(), isFalse);
    },
  );

  test(
    'removes staging and publishes nothing when the payload is corrupt',
    () async {
      final zip = testZipBytes([('a.txt', utf8.encode('alpha' * 200))]);
      final archive = await write('broken.zip', zip);
      final reader = await ArchiveReader.open(archive);
      final entry = reader.entries.single;
      await reader.close();
      final raf = await File(archive).open(mode: FileMode.append);
      await raf.setPosition(entry.localHeaderOffset + 26);
      final lengths = await raf.read(4);
      await raf.close();
      final nameLength = lengths[0] | lengths[1] << 8;
      final extraLength = lengths[2] | lengths[3] << 8;
      final dataOffset =
          entry.localHeaderOffset + 30 + nameLength + extraLength;
      final file = await File(archive).open(mode: FileMode.append);
      await file.setPosition(dataOffset + 4);
      await file.writeByte(0x00);
      await file.close();

      await expectLater(
        runArchiveExtraction(
          request(archive),
          onProgress: (_) {},
          isCancelled: () => false,
        ),
        throwsA(isA<ArchiveCorruptedException>()),
      );
      expect(await Directory(p.join(temp.path, 'photos')).exists(), isFalse);
      expect(
        temp.listSync().where(
          (e) => p.basename(e.path).startsWith('.asterlink-archive-'),
        ),
        isEmpty,
      );
    },
  );

  test('cancellation cleans the staging folder', () async {
    final archive = await write(
      'photos.dzip',
      testDzipBytes([('a.txt', utf8.encode('alpha'))]),
    );
    await expectLater(
      runArchiveExtraction(
        request(archive),
        onProgress: (_) {},
        isCancelled: () => true,
      ),
      throwsA(isA<ArchiveExtractionCancelled>()),
    );
    expect(await Directory(p.join(temp.path, 'photos')).exists(), isFalse);
    expect(
      temp.listSync().where(
        (e) => p.basename(e.path).startsWith('.asterlink-archive-'),
      ),
      isEmpty,
    );
  });

  test('worker isolate extracts the encrypted sample with progress', () async {
    final extraction = ArchiveExtraction(
      request: ArchiveExtractionRequest(
        archivePath: 'test/fixtures/archive/vconet-blog-aes256-123456789.dzip',
        parentDirectory: temp.path,
        folderName: 'sample',
        password: '123456789',
      ),
      onProgress: (_) {},
    );
    final result = await extraction.start();
    expect(result.directory, p.join(temp.path, 'sample'));
    expect(result.files, 1);
    expect(
      await File(p.join(result.directory, 'test.txt')).readAsString(),
      'hello,world',
    );
  });

  test('worker isolate reports a wrong password as a password error', () async {
    final extraction = ArchiveExtraction(
      request: ArchiveExtractionRequest(
        archivePath: 'test/fixtures/archive/vconet-blog-aes256-123456789.dzip',
        parentDirectory: temp.path,
        folderName: 'sample',
        password: 'wrong-password',
      ),
    );
    await expectLater(
      extraction.start(),
      throwsA(isA<ArchivePasswordException>()),
    );
    expect(await Directory(p.join(temp.path, 'sample')).exists(), isFalse);
    expect(
      temp.listSync().where(
        (e) => p.basename(e.path).startsWith('.asterlink-archive-'),
      ),
      isEmpty,
    );
  });
}
