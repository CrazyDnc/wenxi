import 'dart:async';

import 'archive_entry.dart';
import 'archive_format.dart';

/// Read-only view of one archive, independent of the container format.
///
/// The extractor only needs the entry list and a decrypted, decompressed byte
/// stream per entry; ZIP/dzip, tar and tar.gz each supply those through their
/// own [ArchiveReader] implementation. Path validation, staging and cleanup
/// stay in the shared extractor.
abstract class ArchiveContents {
  ArchiveFormat get format;
  List<ArchiveEntry> get entries;
  bool get hasEncryptedEntries;
  int get totalUncompressedSize;
  Stream<List<int>> openEntry(ArchiveEntry entry, {String? password});
  Future<void> close();
}
