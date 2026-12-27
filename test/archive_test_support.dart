import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Builds a ZIP with `archive`'s encoder for archive-reader tests.
Uint8List testZipBytes(
  List<(String, List<int>)> files, {
  String? password,
  bool store = false,
}) {
  final archive = Archive();
  for (final (name, bytes) in files) {
    final file = ArchiveFile(name, bytes.length, bytes);
    if (store) file.compression = CompressionType.none;
    archive.add(file);
  }
  return Uint8List.fromList(ZipEncoder(password: password).encode(archive));
}

/// Replaces ZIP record signatures with dzip's `UA` signatures.
///
/// Test payloads must not contain a four-byte PK record signature themselves.
Uint8List asDzipBytes(Uint8List zip) {
  final bytes = Uint8List.fromList(zip);
  for (var i = 0; i + 4 <= bytes.length; i++) {
    if (bytes[i] != 0x50 || bytes[i + 1] != 0x4b) continue;
    final third = bytes[i + 2], fourth = bytes[i + 3];
    if ((third == 0x03 && fourth == 0x04) ||
        (third == 0x01 && fourth == 0x02) ||
        (third == 0x05 && fourth == 0x06) ||
        (third == 0x07 && fourth == 0x08) ||
        (third == 0x06 && fourth == 0x06) ||
        (third == 0x06 && fourth == 0x07)) {
      bytes[i] = 0x55;
      bytes[i + 1] = 0x41;
    }
  }
  return bytes;
}

Uint8List testDzipBytes(
  List<(String, List<int>)> files, {
  String? password,
  bool store = false,
}) => asDzipBytes(testZipBytes(files, password: password, store: store));

/// Builds a tar archive with `archive`'s TarEncoder (plain ustar blocks).
Uint8List testTarBytes(List<(String, List<int>)> files) {
  final archive = Archive();
  for (final (name, bytes) in files) {
    if (name.endsWith('/')) {
      archive.add(ArchiveFile.directory(name));
    } else {
      archive.add(ArchiveFile(name, bytes.length, bytes));
    }
  }
  return Uint8List.fromList(TarEncoder().encode(archive));
}
