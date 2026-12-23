import 'package:asterlink/archive/archive_path_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('keeps safe relative entry names', () {
    expect(archiveEntryRelativePath('dir/file.txt'), 'dir/file.txt');
    expect(archiveEntryRelativePath('a/./b//c'), 'a/b/c');
    expect(archiveEntryRelativePath('dir/'), 'dir');
    expect(archiveEntryRelativePath('名字/文件.txt'), '名字/文件.txt');
  });

  test('treats backslashes as separators', () {
    expect(archiveEntryRelativePath(r'dir\file.txt'), 'dir/file.txt');
  });

  test('rejects paths that could escape the staging directory', () {
    expect(archiveEntryRelativePath('../evil'), isNull);
    expect(archiveEntryRelativePath('a/../../evil'), isNull);
    expect(archiveEntryRelativePath('/etc/passwd'), isNull);
    expect(archiveEntryRelativePath(r'\etc\passwd'), isNull);
    expect(archiveEntryRelativePath(r'C:\Windows\evil'), isNull);
    expect(archiveEntryRelativePath('C:/evil'), isNull);
    expect(archiveEntryRelativePath('a\x00b'), isNull);
    expect(archiveEntryRelativePath(''), isNull);
    expect(archiveEntryRelativePath('./'), isNull);
    expect(archiveEntryRelativePath('..'), isNull);
  });

  test('rejects absurd path lengths', () {
    expect(archiveEntryRelativePath('a' * 256), isNull);
    expect(archiveEntryRelativePath(List.filled(300, 'abc').join('/')), isNull);
  });
}
