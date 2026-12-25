import 'archive_format.dart';
import 'archive_opener.dart';

/// Lightweight summary shown by extraction entry points before running the
/// worker. The reader is closed before the future completes.
class ArchivePreview {
  const ArchivePreview({
    required this.format,
    required this.fileCount,
    required this.totalBytes,
    required this.encrypted,
  });

  final ArchiveFormat format;
  final int fileCount;
  final int totalBytes;
  final bool encrypted;
}

Future<ArchivePreview> inspectArchive(String path) async {
  final reader = await openArchiveContents(path);
  try {
    return ArchivePreview(
      format: reader.format,
      fileCount: reader.entries.where((entry) => !entry.isDirectory).length,
      totalBytes: reader.totalUncompressedSize,
      encrypted: reader.hasEncryptedEntries,
    );
  } finally {
    await reader.close();
  }
}
