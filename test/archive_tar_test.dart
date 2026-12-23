import 'dart:convert';
import 'dart:io';

import 'package:asterlink/archive/archive_errors.dart';
import 'package:asterlink/archive/archive_extractor.dart';
import 'package:asterlink/archive/archive_format.dart';
import 'package:asterlink/archive/archive_opener.dart';
import 'package:asterlink/archive/tar_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'archive_test_support.dart';

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('asterlink-tar-test-');
  });
  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  Future<String> write(String name, List<int> bytes) async {
    final path = p.join(temp.path, name);
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  final files = <(String, List<int>)>[
    ('a.txt', utf8.encode('alpha')),
    ('dir/b.txt', utf8.encode('beta beta')),
  ];

  test('detects plain tar and reads its entries', () async {
    final bytes = testTarBytes(files);
    expect(archiveFormatFromHeader(bytes), ArchiveFormat.tar);
    final reader = await TarArchiveReader.open(await write('test.tar', bytes));
    addTearDown(reader.close);
    expect(reader.format, ArchiveFormat.tar);
    expect(reader.entries.map((entry) => entry.name), ['a.txt', 'dir/b.txt']);
    expect(reader.hasEncryptedEntries, isFalse);
    expect(reader.totalUncompressedSize, 5 + 9);
    expect(
      await reader.readEntryBytes(reader.entries[0]),
      utf8.encode('alpha'),
    );
    expect(
      await reader.readEntryBytes(reader.entries[1]),
      utf8.encode('beta beta'),
    );
  });

  test('reads a gzip-compressed tar through the temp-tar wrapper', () async {
    final gz = gzip.encode(testTarBytes(files));
    final path = await write('test.tar.gz', gz);
    expect(archiveFormatFromHeader(gz), ArchiveFormat.tarGz);
    final reader = await TarArchiveReader.open(path, compressed: true);
    addTearDown(reader.close);
    expect(reader.format, ArchiveFormat.tarGz);
    expect(reader.entries.map((entry) => entry.name), ['a.txt', 'dir/b.txt']);
    expect(
      await reader.readEntryBytes(reader.entries[1]),
      utf8.encode('beta beta'),
    );
  });

  test(
    'openArchiveContents dispatches tar and tar.gz to the tar reader',
    () async {
      final plain = await openArchiveContents(
        await write('a.tar', testTarBytes(files)),
      );
      addTearDown(plain.close);
      expect(plain, isA<TarArchiveReader>());
      expect(plain.format, ArchiveFormat.tar);

      final gz = await openArchiveContents(
        await write('b.tgz', gzip.encode(testTarBytes(files))),
      );
      addTearDown(gz.close);
      expect(gz.format, ArchiveFormat.tarGz);
    },
  );

  test('rejects a tar whose header checksum is corrupt', () async {
    final bytes = testTarBytes(files);
    bytes[148] = bytes[148] == 0x30 ? 0x31 : 0x30;
    final path = await write('bad.tar', bytes);
    await expectLater(
      TarArchiveReader.open(path),
      throwsA(isA<ArchiveCorruptedException>()),
    );
  });

  test('support-name gate covers tar, tar.gz and tgz but not 7z', () {
    expect(isSupportedArchiveName('a.tar'), isTrue);
    expect(isSupportedArchiveName('a.tar.gz'), isTrue);
    expect(isSupportedArchiveName('a.TGZ'), isTrue);
    expect(isSupportedArchiveName('a.zip'), isTrue);
    expect(isSupportedArchiveName('a.dzip'), isTrue);
    expect(isSupportedArchiveName('a.7z'), isFalse);
    expect(isSupportedArchiveName('a.rar'), isFalse);
  });

  test('the shared extractor reads tar.gz and skips traversal names', () async {
    final path = await write(
      'bundle.tgz',
      gzip.encode(
        testTarBytes([
          ('ok.txt', utf8.encode('ok')),
          ('../evil.txt', utf8.encode('evil')),
        ]),
      ),
    );
    final result = await runArchiveExtraction(
      ArchiveExtractionRequest(
        archivePath: path,
        parentDirectory: temp.path,
        folderName: 'out',
      ),
      onProgress: (_) {},
      isCancelled: () => false,
    );
    expect(result.files, 1);
    expect(result.skipped, 1);
    expect(await File(p.join(result.directory, 'ok.txt')).readAsString(), 'ok');
    expect(await File(p.join(temp.parent.path, 'evil.txt')).exists(), isFalse);
  });
}
