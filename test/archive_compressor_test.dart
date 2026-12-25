import 'dart:io';

import 'package:asterlink/archive/archive_compressor.dart';
import 'package:asterlink/archive/archive_extractor.dart';
import 'package:asterlink/archive/archive_format.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('asterlink-archive-compress-');
  });
  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  ArchiveCompressionRequest request(
    String sourcePath, {
    required ArchiveFormat format,
    String? targetName,
  }) => ArchiveCompressionRequest(
    sourcePath: sourcePath,
    parentDirectory: temp.path,
    targetName:
        targetName ?? archiveCompressionName(p.basename(sourcePath), format),
    format: format,
  );

  Future<ArchiveCompressionResult> compress(
    ArchiveCompressionRequest request, {
    void Function(ArchiveCompressionProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) => runArchiveCompression(
    request,
    onProgress: onProgress ?? (_) {},
    isCancelled: isCancelled ?? () => false,
  );

  Future<Directory> extract(
    String archivePath, {
    required String folderName,
  }) async {
    final result = await runArchiveExtraction(
      ArchiveExtractionRequest(
        archivePath: archivePath,
        parentDirectory: temp.path,
        folderName: folderName,
      ),
      onProgress: (_) {},
      isCancelled: () => false,
    );
    return Directory(result.directory);
  }

  for (final format in [ArchiveFormat.zip, ArchiveFormat.dzip]) {
    test(
      'compresses a folder to ${format.name} and extracts it back',
      () async {
        final source = Directory(p.join(temp.path, 'photos'));
        await Directory(p.join(source.path, 'nested')).create(recursive: true);
        await Directory(p.join(source.path, 'empty')).create();
        await File(p.join(source.path, 'a.txt')).writeAsString('alpha');
        await File(
          p.join(source.path, 'nested', 'b.txt'),
        ).writeAsString('beta');
        final progress = <ArchiveCompressionProgress>[];
        final result = await compress(
          request(source.path, format: format),
          onProgress: progress.add,
        );
        expect(p.basename(result.path), 'photos.${format.name}');
        expect(result.files, 2);
        expect(result.skipped, 0);
        expect(result.bytes, 'alpha'.length + 'beta'.length);
        expect(progress.last.filesDone, progress.last.filesTotal);
        expect(progress.last.bytesDone, progress.last.bytesTotal);

        final out = await extract(
          result.path,
          folderName: 'out-${format.name}',
        );
        expect(
          await File(p.join(out.path, 'photos', 'a.txt')).readAsString(),
          'alpha',
        );
        expect(
          await File(
            p.join(out.path, 'photos', 'nested', 'b.txt'),
          ).readAsString(),
          'beta',
        );
        expect(
          await Directory(p.join(out.path, 'photos', 'empty')).exists(),
          isTrue,
        );
        final head = await File(result.path).openRead(0, 4).first;
        expect(
          head,
          format == ArchiveFormat.dzip
              ? [0x55, 0x41, 0x03, 0x04]
              : [0x50, 0x4b, 0x03, 0x04],
        );
        expect(
          temp.listSync().where(
            (entity) =>
                p.basename(entity.path).startsWith('.asterlink-compress-'),
          ),
          isEmpty,
        );
      },
    );
  }

  test(
    'dzip keeps payload bytes that look like ZIP record signatures',
    () async {
      final payload = <int>[
        0x50,
        0x4b,
        0x03,
        0x04,
        0x50,
        0x4b,
        0x01,
        0x02,
        0x50,
        0x4b,
        0x05,
        0x06,
        0x50,
        0x4b,
        0x07,
        0x08,
        1,
        2,
        3,
        4,
      ];
      final source = File(p.join(temp.path, 'payload.bin'));
      await source.writeAsBytes(payload);
      final result = await compress(
        request(source.path, format: ArchiveFormat.dzip),
      );
      final out = await extract(result.path, folderName: 'out');
      expect(
        await File(p.join(out.path, 'payload.bin')).readAsBytes(),
        payload,
      );
    },
  );

  test('dzip also uses UA signatures for its data descriptor', () async {
    final source = File(p.join(temp.path, 'note.txt'));
    await source.writeAsString('alpha');
    final result = await compress(
      request(source.path, format: ArchiveFormat.dzip),
    );
    final bytes = await File(result.path).readAsBytes();
    bool contains(List<int> signature) {
      for (var i = 0; i + signature.length <= bytes.length; i++) {
        var matches = true;
        for (var j = 0; j < signature.length; j++) {
          if (bytes[i + j] != signature[j]) {
            matches = false;
            break;
          }
        }
        if (matches) return true;
      }
      return false;
    }

    expect(contains([0x55, 0x41, 0x07, 0x08]), isTrue);
    expect(contains([0x50, 0x4b, 0x07, 0x08]), isFalse);
  });

  test('numbers a colliding archive name instead of overwriting it', () async {
    await File(p.join(temp.path, 'note.txt')).writeAsString('source');
    final existing = File(p.join(temp.path, 'note.txt.zip'));
    await existing.writeAsString('existing');
    final result = await compress(
      request(p.join(temp.path, 'note.txt'), format: ArchiveFormat.zip),
    );
    expect(p.basename(result.path), 'note.txt (2).zip');
    expect(await existing.readAsString(), 'existing');
    final out = await extract(result.path, folderName: 'out');
    expect(await File(p.join(out.path, 'note.txt')).readAsString(), 'source');
  });

  test('cancelling removes the temporary and final archive', () async {
    final source = Directory(p.join(temp.path, 'big'));
    await source.create();
    await File(p.join(source.path, 'a.txt')).writeAsString('alpha');
    await File(p.join(source.path, 'b.txt')).writeAsString('beta');
    var cancelled = false;
    await expectLater(
      compress(
        request(source.path, format: ArchiveFormat.zip),
        onProgress: (progress) {
          if (progress.filesDone >= 1) cancelled = true;
        },
        isCancelled: () => cancelled,
      ),
      throwsA(isA<ArchiveCompressionCancelled>()),
    );
    expect(
      temp.listSync().where(
        (entity) =>
            p.basename(entity.path).startsWith('.asterlink-compress-') ||
            p.basename(entity.path) == 'big.zip',
      ),
      isEmpty,
    );
  });

  test('an empty folder still produces a readable archive', () async {
    final source = Directory(p.join(temp.path, 'empty'));
    await source.create();
    final result = await compress(
      request(source.path, format: ArchiveFormat.zip),
    );
    expect(result.files, 0);
    final out = await extract(result.path, folderName: 'out');
    expect(await Directory(p.join(out.path, 'empty')).exists(), isTrue);
  });

  test('symbolic links are skipped instead of followed', () async {
    if (Platform.isWindows) return;
    final source = Directory(p.join(temp.path, 'linked'));
    await source.create();
    await File(p.join(source.path, 'real.txt')).writeAsString('real');
    await Link(
      p.join(source.path, 'link.txt'),
    ).create(p.join(source.path, 'real.txt'));
    final result = await compress(
      request(source.path, format: ArchiveFormat.zip),
    );
    expect(result.skipped, 1);
    final out = await extract(result.path, folderName: 'out');
    expect(await File(p.join(out.path, 'linked', 'real.txt')).exists(), isTrue);
    expect(
      await FileSystemEntity.type(
        p.join(out.path, 'linked', 'link.txt'),
        followLinks: false,
      ),
      FileSystemEntityType.notFound,
    );
  });
}
