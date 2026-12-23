import 'archive_contents.dart';
import 'archive_errors.dart';
import 'archive_format.dart';
import 'archive_reader.dart';
import 'tar_reader.dart';

/// Opens an archive using content-based format detection and returns the
/// matching [ArchiveContents] implementation.
Future<ArchiveContents> openArchiveContents(String path) async {
  final format = await detectArchiveFormat(path);
  switch (format) {
    case ArchiveFormat.zip:
    case ArchiveFormat.dzip:
      return ArchiveReader.open(path);
    case ArchiveFormat.tar:
      return TarArchiveReader.open(path);
    case ArchiveFormat.tarGz:
      return TarArchiveReader.open(path, compressed: true);
    case null:
      throw const ArchiveUnsupportedException('不是支持的压缩包格式');
  }
}
