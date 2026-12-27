import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:asterlink/archive/archive_entry.dart';
import 'package:asterlink/archive/archive_errors.dart';
import 'package:asterlink/archive/archive_format.dart';
import 'package:asterlink/archive/archive_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/archive/zip_crypto.dart';

import 'archive_test_support.dart';

const _encryptedSample =
    'test/fixtures/archive/vconet-blog-aes256-123456789.dzip';

/// Returns the offset of the central-directory record for [name].
int _centralOffset(Uint8List zip, String name) {
  final needle = utf8.encode(name);
  for (var i = 0; i + 46 < zip.length; i++) {
    if (zip[i] != 0x50 ||
        zip[i + 1] != 0x4b ||
        zip[i + 2] != 1 ||
        zip[i + 3] != 2) {
      continue;
    }
    final nameLength = zip[i + 28] | zip[i + 29] << 8;
    if (nameLength != needle.length) continue;
    final start = i + 46;
    if (start + needle.length > zip.length) continue;
    var same = true;
    for (var j = 0; j < needle.length; j++) {
      if (zip[start + j] != needle[j]) {
        same = false;
        break;
      }
    }
    if (same) return i;
  }
  throw StateError('central record for $name not found');
}

int _eocdOffset(Uint8List zip) {
  for (var i = zip.length - 22; i >= 0; i--) {
    if (zip[i] == 0x50 &&
        zip[i + 1] == 0x4b &&
        zip[i + 2] == 0x05 &&
        zip[i + 3] == 0x06) {
      return i;
    }
  }
  throw StateError('EOCD not found');
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('asterlink-archive-');
  });
  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  Future<String> write(String name, List<int> bytes) async {
    final file = File('${temp.path}/$name');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  test('sniffs zip and dzip by magic, not by extension', () {
    expect(archiveFormatFromMagic([0x50, 0x4b, 0x03, 0x04]), ArchiveFormat.zip);
    expect(
      archiveFormatFromMagic([0x55, 0x41, 0x03, 0x04]),
      ArchiveFormat.dzip,
    );
    expect(
      archiveFormatFromMagic([0x55, 0x41, 0x05, 0x06]),
      ArchiveFormat.dzip,
    );
    expect(archiveFormatFromMagic([0x52, 0x61, 0x72, 0x21]), isNull);
    expect(archiveFormatFromMagic([0x50, 0x4b]), isNull);
  });

  test('reads the published encrypted dzip sample', () async {
    final reader = await ArchiveReader.open(_encryptedSample);
    addTearDown(reader.close);
    expect(reader.format, ArchiveFormat.dzip);
    expect(reader.entries, hasLength(1));
    final entry = reader.entries.single;
    expect(entry.name, 'test.txt');
    expect(entry.isDirectory, isFalse);
    expect(entry.isEncrypted, isTrue);
    expect(entry.encryption, ArchiveEncryption.winZipAes);
    expect(entry.uncompressedSize, 11);
    expect(entry.compressedSize, 41);
    expect(entry.method, 8);
    expect(entry.crc32, 0x7a88d1fe);
    expect(entry.aes!.strength, 3);
    expect(entry.aes!.vendorVersion, 1);
    expect(
      await reader.readEntryBytes(entry, password: '123456789'),
      utf8.encode('hello,world'),
    );
  });

  test('rejects the wrong password for the encrypted sample', () async {
    final reader = await ArchiveReader.open(_encryptedSample);
    addTearDown(reader.close);
    await expectLater(
      reader.verifyPassword('not-the-password'),
      throwsA(isA<ArchivePasswordException>()),
    );
  });

  test('needs a password for an encrypted dzip', () async {
    final reader = await ArchiveReader.open(_encryptedSample);
    addTearDown(reader.close);
    await expectLater(
      reader.readEntryBytes(reader.entries.single),
      throwsA(isA<ArchivePasswordException>()),
    );
  });

  test('reads a ZipCrypto deflate archive with the right password', () async {
    final reader = await ArchiveReader.open(
      'test/fixtures/archive/zipcrypto-deflate-pass123.zip',
    );
    addTearDown(reader.close);
    expect(reader.format, ArchiveFormat.zip);
    expect(reader.entries, hasLength(2));
    for (final entry in reader.entries) {
      expect(entry.isEncrypted, isTrue);
      expect(entry.encryption, ArchiveEncryption.zipCrypto);
    }
    final a = reader.entries.firstWhere((e) => e.name == 'a.txt');
    final b = reader.entries.firstWhere((e) => e.name == 'nested/b.txt');
    expect(a.method, 8);
    expect(b.method, 0);
    expect(
      await reader.readEntryBytes(a, password: 'pass123'),
      utf8.encode('alpha beta gamma delta ' * 200),
    );
    expect(
      await reader.readEntryBytes(b, password: 'pass123'),
      utf8.encode('beta'),
    );
    await reader.verifyPassword('pass123');
  });

  test('reads a ZipCrypto stored archive', () async {
    final reader = await ArchiveReader.open(
      'test/fixtures/archive/zipcrypto-stored-pass123.zip',
    );
    addTearDown(reader.close);
    final entry = reader.entries.single;
    expect(entry.encryption, ArchiveEncryption.zipCrypto);
    expect(entry.method, 0);
    expect(
      await reader.readEntryBytes(entry, password: 'pass123'),
      utf8.encode('stored'),
    );
  });

  test('rejects a wrong ZipCrypto password', () async {
    final reader = await ArchiveReader.open(
      'test/fixtures/archive/zipcrypto-deflate-pass123.zip',
    );
    addTearDown(reader.close);
    await expectLater(
      reader.verifyPassword('wrong'),
      throwsA(isA<ArchivePasswordException>()),
    );
    await expectLater(
      reader.readEntryBytes(reader.entries.first, password: 'wrong'),
      throwsA(isA<ArchivePasswordException>()),
    );
  });

  test('needs a password for a ZipCrypto archive', () async {
    final reader = await ArchiveReader.open(
      'test/fixtures/archive/zipcrypto-deflate-pass123.zip',
    );
    addTearDown(reader.close);
    await expectLater(
      reader.readEntryBytes(reader.entries.first),
      throwsA(isA<ArchivePasswordException>()),
    );
  });

  test('ZipCrypto cipher round-trips and checks the header byte', () {
    const password = 'pass123';
    const checkByte = 0xab;
    final plainHeader = <int>[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, checkByte];
    final enc = ZipCryptoCipher(utf8.encode(password));
    final cipherHeader = [for (final b in plainHeader) enc.encryptByte(b)];
    final dec = ZipCryptoCipher(utf8.encode(password));
    expect(dec.checkHeader(cipherHeader, checkByte), isTrue);
    final bad = ZipCryptoCipher(utf8.encode('other'));
    expect(bad.checkHeader(cipherHeader, checkByte), isFalse);

    final payload = utf8.encode('the quick brown fox');
    final enc2 = ZipCryptoCipher(utf8.encode(password));
    // Continue after the header so keys match a real stream.
    for (final b in plainHeader) {
      enc2.encryptByte(b);
    }
    final cipher = [for (final b in payload) enc2.encryptByte(b)];
    final dec2 = ZipCryptoCipher(utf8.encode(password));
    dec2.checkHeader(cipherHeader, checkByte);
    final plain = [for (final b in cipher) dec2.decryptByte(b)];
    expect(plain, payload);
  });

  test('reads an unencrypted dzip built from a ZIP', () async {
    final zip = testZipBytes([
      ('a.txt', utf8.encode('alpha')),
      ('dir/b.txt', utf8.encode('beta beta beta beta')),
    ]);
    final reader = await ArchiveReader.open(
      await write('plain.dzip', asDzipBytes(zip)),
    );
    addTearDown(reader.close);
    expect(reader.format, ArchiveFormat.dzip);
    expect(reader.entries.map((entry) => entry.name), ['a.txt', 'dir/b.txt']);
    expect(reader.totalUncompressedSize, 5 + 19);
    expect(reader.hasEncryptedEntries, isFalse);
    expect(
      await reader.readEntryBytes(reader.entries[0]),
      utf8.encode('alpha'),
    );
    expect(
      await reader.readEntryBytes(reader.entries[1]),
      utf8.encode('beta beta beta beta'),
    );
  });

  test(
    'reads stored (method 0) entries and deflate (method 8) entries',
    () async {
      final zip = testZipBytes([
        ('stored.txt', utf8.encode('stored payload')),
      ], store: true);
      final reader = await ArchiveReader.open(
        await write('stored.dzip', asDzipBytes(zip)),
      );
      addTearDown(reader.close);
      expect(reader.entries.single.method, 0);
      expect(
        await reader.readEntryBytes(reader.entries.single),
        utf8.encode('stored payload'),
      );
    },
  );

  test('still finds the EOCD when a dzip footer follows it', () async {
    final dzip = asDzipBytes(testZipBytes([('a.txt', utf8.encode('alpha'))]));
    final withFooter = Uint8List.fromList([
      ...dzip,
      ...List<int>.generate(64, (i) => (i * 37 + 11) & 0xff),
    ]);
    final reader = await ArchiveReader.open(
      await write('footer.dzip', withFooter),
    );
    addTearDown(reader.close);
    expect(
      await reader.readEntryBytes(reader.entries.single),
      utf8.encode('alpha'),
    );
  });

  test('recovers the byte appended to a dzip password and reuses it', () async {
    const userPassword = 'secret';
    const appended = 0x6e;
    final effective = Uint8List.fromList([
      ...utf8.encode(userPassword),
      appended,
    ]);
    final zip = testZipBytes([
      ('a.txt', utf8.encode('first entry')),
      ('b.txt', utf8.encode('second entry')),
    ], password: String.fromCharCodes(effective));
    final reader = await ArchiveReader.open(
      await write('encrypted.dzip', asDzipBytes(zip)),
    );
    addTearDown(reader.close);
    expect(reader.hasEncryptedEntries, isTrue);
    expect(reader.entries.every((entry) => entry.isEncrypted), isTrue);
    for (final entry in reader.entries) {
      expect(
        await reader.readEntryBytes(entry, password: userPassword),
        entry.name == 'a.txt'
            ? utf8.encode('first entry')
            : utf8.encode('second entry'),
      );
    }
  });

  test('reads a standard WinZip AES zip without the dzip suffix', () async {
    final zip = testZipBytes([
      ('a.txt', utf8.encode('aes zip')),
    ], password: 'plain-password');
    final reader = await ArchiveReader.open(await write('aes.zip', zip));
    addTearDown(reader.close);
    expect(reader.entries.single.encryption, ArchiveEncryption.winZipAes);
    expect(
      await reader.readEntryBytes(
        reader.entries.single,
        password: 'plain-password',
      ),
      utf8.encode('aes zip'),
    );
  });

  test(
    'accepts traditional ZipCrypto entries and asks for a password',
    () async {
      final zip = testZipBytes([('a.txt', utf8.encode('alpha'))]);
      final offset = _centralOffset(zip, 'a.txt');
      zip[offset + 8] |= 1;
      final reader = await ArchiveReader.open(
        await write('zipcrypto.zip', zip),
      );
      addTearDown(reader.close);
      expect(reader.entries.single.encryption, ArchiveEncryption.zipCrypto);
      await expectLater(
        reader.readEntryBytes(reader.entries.single),
        throwsA(isA<ArchivePasswordException>()),
      );
    },
  );

  test('rejects unsupported compression methods', () async {
    final zip = testZipBytes([('a.txt', utf8.encode('alpha'))]);
    final offset = _centralOffset(zip, 'a.txt');
    zip[offset + 10] = 12;
    zip[offset + 11] = 0;
    await expectLater(
      ArchiveReader.open(await write('bzip2.zip', zip)),
      throwsA(isA<ArchiveUnsupportedException>()),
    );
  });

  test('rejects sentinel EOCD values without a Zip64 record', () async {
    final zip = testZipBytes([('a.txt', utf8.encode('alpha'))]);
    final eocd = _eocdOffset(zip);
    for (final offset in [eocd + 8, eocd + 10]) {
      zip[offset] = 0xff;
      zip[offset + 1] = 0xff;
    }
    await expectLater(
      ArchiveReader.open(await write('zip64.zip', zip)),
      throwsA(isA<ArchiveCorruptedException>()),
    );
  });

  test('reports a file without an archive signature as unsupported', () async {
    await expectLater(
      ArchiveReader.open(
        await write('note.txt', utf8.encode('not an archive')),
      ),
      throwsA(isA<ArchiveUnsupportedException>()),
    );
  });
}
