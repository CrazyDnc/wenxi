import 'dart:io';

/// Archive containers the local extraction feature can read.
///
/// A `.dzip` file is a ZIP whose record signatures start with `UA` instead of
/// `PK`. Both formats share the reader in `archive_reader.dart`; this enum only
/// selects the signature set.
enum ArchiveFormat {
  zip('ZIP'),
  dzip('DZIP');

  const ArchiveFormat(this.label);
  final String label;
}

// Little-endian uint32 of the first four bytes.
const _zipLocalHeader = 0x04034b50;
const _zipCentralHeader = 0x02014b50;
const _zipEndOfCentralDirectory = 0x06054b50;
const _dzipLocalHeader = 0x04034155;
const _dzipCentralHeader = 0x02014155;
const _dzipEndOfCentralDirectory = 0x06054155;

/// Picks a container from the file's first four bytes. The extension is only a
/// hint for the picker; a renamed `.dzip` must still be recognised by content.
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
    _dzipLocalHeader ||
    _dzipCentralHeader ||
    _dzipEndOfCentralDirectory => ArchiveFormat.dzip,
    _ => null,
  };
}

Future<ArchiveFormat?> detectArchiveFormat(String path) async {
  final handle = await File(path).open();
  try {
    return archiveFormatFromMagic(await handle.read(4));
  } finally {
    await handle.close();
  }
}
