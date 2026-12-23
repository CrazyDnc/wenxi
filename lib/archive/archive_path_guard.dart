/// Validation for archive entry names before any filesystem call.
///
/// The extractor builds target paths only from the returned components, so a
/// crafted `../`, absolute path, drive letter or backslash path cannot escape
/// the staging directory. Returns null for names that must be skipped.
String? archiveEntryRelativePath(String rawName) {
  if (rawName.isEmpty || rawName.contains('\x00')) return null;
  var name = rawName.replaceAll('\\', '/');
  if (name.startsWith('/')) return null;
  // A Windows drive prefix is not a separator on macOS, but a zip that carries
  // it is malformed; treat it as absolute instead of creating "C:" folders.
  if (RegExp(r'^[A-Za-z]:').hasMatch(name)) return null;
  final parts = <String>[];
  for (final part in name.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') return null;
    parts.add(part);
  }
  if (parts.isEmpty) return null;
  final relative = parts.join('/');
  if (relative.length > 1024) return null;
  if (parts.any((part) => part.length > 255)) return null;
  return relative;
}
