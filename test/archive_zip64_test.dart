import 'dart:convert';
import 'dart:io';

import 'package:asterlink/archive/archive_compressor.dart';
import 'package:asterlink/archive/archive_format.dart';
import 'package:asterlink/archive/archive_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'archive_test_support.dart';

const _fourGb = 4 * 1024 * 1024 * 1024;

Future<ArchiveCompressionResult> _compress(
  String sourcePath,
  Directory parent,
  String targetName,
  ArchiveFormat format,
) =>
    // The isolate wrapper matches the production path and keeps the heavy
    // deflate/CRC work out of the slow test zone.
    ArchiveCompression(
      request: ArchiveCompressionRequest(
        sourcePath: sourcePath,
        parentDirectory: parent.path,
        targetName: targetName,
        format: format,
      ),
    ).start();

Future<bool> _tailHasSignature(String path, int signature) async {
  final file = File(path);
  final length = await file.length();
  final handle = await file.open();
  try {
    final start = length < 4096 ? 0 : length - 4096;
    await handle.setPosition(start);
    final tail = await handle.read(length - start);
    for (var i = 0; i + 4 <= tail.length; i++) {
      final value =
          tail[i] | tail[i + 1] << 8 | tail[i + 2] << 16 | tail[i + 3] << 24;
      if (value == signature) return true;
    }
    return false;
  } finally {
    await handle.close();
  }
}

void main() {
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wenxi-zip64-');
  });
  tearDown(() async {
    // Sync teardown: async per-file operations are extremely slow in the
    // test zone on large directories.
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('reads Python force_zip64 local extra and 8-byte data descriptors', () async {
    final fixture = File('test/fixtures/archive/zip64-forced-small.zip');
    final reader = await ArchiveReader.open(fixture.path);
    addTearDown(reader.close);
    expect(reader.entries.map((e) => e.name), ['hello.txt', 'plain.txt']);
    expect(
      utf8.decode(await reader.readEntryBytes(reader.entries[0])),
      'hello zip64',
    );
    expect(
      utf8.decode(await reader.readEntryBytes(reader.entries[1])),
      'no zip64 here',
    );

    final dzip = File(p.join(temp.path, 'forced.dzip'));
    await dzip.writeAsBytes(asDzipBytes(await fixture.readAsBytes()));
    final dzipReader = await ArchiveReader.open(dzip.path);
    addTearDown(dzipReader.close);
    expect(dzipReader.format, ArchiveFormat.dzip);
    expect(
      utf8.decode(await dzipReader.readEntryBytes(dzipReader.entries[0])),
      'hello zip64',
    );
  });

  test('resolves Zip64 EOCD sentinels and 64-bit central sizes', () async {
    final fixture = File('test/fixtures/archive/zip64-eocd-declared.zip');
    final reader = await ArchiveReader.open(fixture.path);
    addTearDown(reader.close);
    expect(reader.entries.length, 2);
    expect(reader.entries[0].name, 'huge.bin');
    expect(reader.entries[0].uncompressedSize, 5 * 1024 * 1024 * 1024);
    expect(reader.totalUncompressedSize, 5 * 1024 * 1024 * 1024 + 18);
    expect(
      utf8.decode(await reader.readEntryBytes(reader.entries[1])),
      'small file content',
    );

    final dzip = File(p.join(temp.path, 'declared.dzip'));
    await dzip.writeAsBytes(asDzipBytes(await fixture.readAsBytes()));
    final dzipReader = await ArchiveReader.open(dzip.path);
    addTearDown(dzipReader.close);
    expect(dzipReader.entries[0].uncompressedSize, 5 * 1024 * 1024 * 1024);
    expect(
      utf8.decode(await dzipReader.readEntryBytes(dzipReader.entries[1])),
      'small file content',
    );
  });

  test(
    'compresses a file beyond 4GB with Zip64 and reads it back',
    () async {
      // A sparse file: 4GB+7 of zeros costs almost no real disk space, while
      // the declared uncompressed size forces the Zip64 records.
      final big = File(p.join(temp.path, 'big.bin'));
      final handle = await big.open(mode: FileMode.write);
      await handle.truncate(_fourGb + 7);
      await handle.close();

      final result = await _compress(
        big.path,
        temp,
        'big.zip',
        ArchiveFormat.zip,
      );
      // Zeros compress ~1000:1, so the physical archive stays far below 4GB:
      // only the entry's declared size overflows (central 0xFFFFFFFF sentinel
      // + Zip64 extra), not the EOCD offset/count. The many-entries test below
      // covers the Zip64 EOCD writer.
      final header = await File(result.path).openRead(0, 30).first;
      expect(header[4] | header[5] << 8, 45);

      final reader = await ArchiveReader.open(result.path);
      addTearDown(reader.close);
      final entry = reader.entries.single;
      expect(entry.name, 'big.bin');
      // The reader can only report this size by resolving the Zip64 extra.
      expect(entry.uncompressedSize, _fourGb + 7);
      // The first chunk must stream through the Zip64 local header extra.
      final first = await reader.openEntry(entry).take(1).toList();
      expect(first.single, isNotEmpty);
    },
    timeout: const Timeout(Duration(minutes: 8)),
  );

  test(
    'compresses more than 65535 entries as ZIP and DZIP',
    () async {
      final dir = Directory(p.join(temp.path, 'many'));
      await dir.create();
      for (var i = 0; i < 65536; i++) {
        File(p.join(dir.path, 'f$i.txt')).createSync();
      }
      for (final format in [ArchiveFormat.zip, ArchiveFormat.dzip]) {
        final result = await _compress(
          dir.path,
          temp,
          'many.${format == ArchiveFormat.dzip ? 'dzip' : 'zip'}',
          format,
        );
        expect(
          await _tailHasSignature(
            result.path,
            archiveZip64EndOfCentralDirectorySignature(format),
          ),
          isTrue,
          reason: '${format.label} needs a Zip64 EOCD beyond 65535 entries',
        );
        final reader = await ArchiveReader.open(result.path);
        // 65536 files plus the root directory entry.
        expect(reader.entries.length, 65537);
        expect(reader.entries.first.isDirectory, isTrue);
        await reader.close();
      }
    },
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
