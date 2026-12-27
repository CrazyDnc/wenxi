import 'dart:io';

/// Archive containers the local extraction feature can read.
///
/// A `.dzip` file is a ZIP whose record signatures start with `UA` instead of
/// `PK`. ZIP and dzip share the signature-driven reader in
/// `archive_reader.dart`; tar and gzip-compressed tar use `tar_reader.dart`.
enum ArchiveFormat {
  zip('ZIP'),
  dzip('DZIP'),
  tar('TAR'),
  tarGz('TAR.GZ');

  const ArchiveFormat(this.label);
  final String label;
}

// Record signatures shared by the ZIP-family reader and writer. DZIP keeps
// the ZIP layout and only swaps these signatures (`PK` -> `UA`).
const zipLocalFileHeaderSignature = 0x04034b50;
const zipCentralDirectoryHeaderSignature = 0x02014b50;
const zipEndOfCentralDirectorySignature = 0x06054b50;
const zipDataDescriptorSignature = 0x08074b50;
const zip64EndOfCentralDirectorySignature = 0x06064b50;
const zip64EndOfCentralDirectoryLocatorSignature = 0x07064b50;

const dzipLocalFileHeaderSignature = 0x04034155;
const dzipCentralDirectoryHeaderSignature = 0x02014155;
const dzipEndOfCentralDirectorySignature = 0x06054155;
const dzipDataDescriptorSignature = 0x08074155;
const dzip64EndOfCentralDirectorySignature = 0x06064155;
const dzip64EndOfCentralDirectoryLocatorSignature = 0x07064155;

int archiveLocalFileHeaderSignature(ArchiveFormat format) =>
    format == ArchiveFormat.dzip
    ? dzipLocalFileHeaderSignature
    : zipLocalFileHeaderSignature;

int archiveCentralDirectoryHeaderSignature(ArchiveFormat format) =>
    format == ArchiveFormat.dzip
    ? dzipCentralDirectoryHeaderSignature
    : zipCentralDirectoryHeaderSignature;

int archiveEndOfCentralDirectorySignature(ArchiveFormat format) =>
    format == ArchiveFormat.dzip
    ? dzipEndOfCentralDirectorySignature
    : zipEndOfCentralDirectorySignature;

int archiveDataDescriptorSignature(ArchiveFormat format) =>
    format == ArchiveFormat.dzip
    ? dzipDataDescriptorSignature
    : zipDataDescriptorSignature;

int archiveZip64EndOfCentralDirectorySignature(ArchiveFormat format) =>
    format == ArchiveFormat.dzip
    ? dzip64EndOfCentralDirectorySignature
    : zip64EndOfCentralDirectorySignature;

int archiveZip64EndOfCentralDirectoryLocatorSignature(ArchiveFormat format) =>
    format == ArchiveFormat.dzip
    ? dzip64EndOfCentralDirectoryLocatorSignature
    : zip64EndOfCentralDirectoryLocatorSignature;

// Little-endian uint32 of the first four bytes.
const _zipLocalHeader = 0x04034b50;
const _zipCentralHeader = 0x02014b50;
const _zipEndOfCentralDirectory = 0x06054b50;
const _dzipLocalHeader = 0x04034155;
const _dzipCentralHeader = 0x02014155;
const _dzipEocd = 0x06054155;

/// Picks a ZIP-family container from the file's first four bytes. The extension
/// is only a hint for the picker; a renamed `.dzip` must still be recognised by
/// content.
///
/// The empty-archive EOCD-only case is accepted too, because an archive with no
/// entries starts with `PK\x05\x06` (or `UA\x05\x06`) rather than a local header.
ArchiveFormat? archiveFormatFromMagic(List<int> head) {
  if (head.length < 4) return null;
  final value = head[0] | head[1] << 8 | head[2] << 16 | head[3] << 24;
  return switch (value) {
    _zipLocalHeader ||
    _zipCentralHeader ||
    _zipEndOfCentralDirectory => ArchiveFormat.zip,
    _dzipLocalHeader || _dzipCentralHeader || _dzipEocd => ArchiveFormat.dzip,
    _ => null,
  };
}

bool _startsGzip(List<int> head) =>
    head.length >= 2 && head[0] == 0x1f && head[1] == 0x8b;

int? _tarOctal(List<int> bytes, int start, int length) {
  // GNU base-256 extension: high bit set on the first byte.
  if (bytes[start] & 0x80 != 0) {
    var value = bytes[start] & 0x7f;
    for (var i = 1; i < length; i++) {
      value = value * 256 + bytes[start + i];
    }
    return value;
  }
  var end = start;
  while (end < start + length && bytes[end] != 0 && bytes[end] != 0x20) {
    end++;
  }
  if (end == start) return 0;
  var value = 0;
  for (var i = start; i < end; i++) {
    final c = bytes[i];
    if (c < 0x30 || c > 0x37) return null;
    value = value * 8 + (c - 0x30);
  }
  return value;
}

/// A tar header is trusted when its checksum matches (unsigned or the older
/// signed-byte convention), optionally with the ustar magic.
bool _looksLikeTarHeader(List<int> head) {
  if (head.length < 512) return false;
  var nonzero = false;
  for (var i = 0; i < 512; i++) {
    if (head[i] != 0) {
      nonzero = true;
      break;
    }
  }
  if (!nonzero) return false;
  final stored = _tarOctal(head, 148, 8);
  if (stored == null) return false;
  var unsignedSum = 0, signedSum = 0;
  for (var i = 0; i < 512; i++) {
    final value = i >= 148 && i < 156 ? 0x20 : head[i];
    unsignedSum += value;
    signedSum += value >= 0x80 ? value - 0x100 : value;
  }
  if (stored == unsignedSum || stored == signedSum) return true;
  final magic = String.fromCharCodes(head.sublist(257, 262));
  return magic == 'ustar';
}

/// Full content-based detection after reading enough bytes for a tar header.
ArchiveFormat? archiveFormatFromHeader(List<int> head) {
  final zipFamily = archiveFormatFromMagic(head);
  if (zipFamily != null) return zipFamily;
  if (_startsGzip(head)) return ArchiveFormat.tarGz;
  if (_looksLikeTarHeader(head)) return ArchiveFormat.tar;
  return null;
}

Future<ArchiveFormat?> detectArchiveFormat(String path) async {
  final handle = await File(path).open();
  try {
    return archiveFormatFromHeader(await handle.read(512));
  } finally {
    await handle.close();
  }
}

/// Names offered the "解压…" action. Content is still sniffed before parsing;
/// this is only the cheap UI gate.
bool isSupportedArchiveName(String name) {
  final lower = name.toLowerCase();
  return lower.endsWith('.zip') ||
      lower.endsWith('.dzip') ||
      lower.endsWith('.tar') ||
      lower.endsWith('.tar.gz') ||
      lower.endsWith('.tgz');
}
