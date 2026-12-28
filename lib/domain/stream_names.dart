/// Naming helpers for sniffed playback manifests (HLS/DASH).
///
/// Shared by the in-app browser (which knows the page title) and the direct
/// download dialog (which only knows the URL).
library;

import '../platform/file_access.dart' show safeFileName;

/// True when a resource URL (or optional content type) looks like an HLS/DASH
/// playback manifest.
bool isStreamUrl(String url, {String? contentType}) {
  final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
  if (path.endsWith('.m3u8') || path.endsWith('.mpd')) return true;
  final type = contentType?.toLowerCase() ?? '';
  return type.contains('mpegurl') || type.contains('dash+xml');
}

bool _genericStreamBase(String base) {
  final name = base.toLowerCase();
  if (name.isEmpty) return true;
  if (const {
    'index',
    'playlist',
    'master',
    'manifest',
    'main',
    'video',
    'media',
    'stream',
    'output',
    'chunklist',
  }.contains(name)) {
    return true;
  }
  return RegExp(
    r'^(index|playlist|master|manifest|chunklist|prog_index|media|video|stream|output)[-_]\d+$',
  ).hasMatch(name);
}

/// Suggests a descriptive default file name for a manifest URL: the manifest's
/// own name when it is descriptive, otherwise the page title, its parent path
/// segment, or the host. Keeps an `.m3u8`/`.mpd` suffix so the HLS engine can
/// pick the final container extension (`.ts`/`.mp4`).
String streamSuggestedName(String url, {String? pageTitle}) {
  final uri = Uri.tryParse(url);
  final segments =
      uri?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const <String>[];
  final file = segments.isNotEmpty ? segments.last : '';
  final lower = file.toLowerCase();
  final ext = lower.endsWith('.mpd') ? '.mpd' : '.m3u8';
  final base = lower.endsWith('.mpd') || lower.endsWith('.m3u8')
      ? file.substring(0, file.lastIndexOf('.'))
      : file;
  String chosen;
  if (!_genericStreamBase(base)) {
    chosen = base;
  } else {
    final title = (pageTitle ?? '').trim();
    if (title.isNotEmpty) {
      chosen = title;
    } else if (segments.length >= 2) {
      chosen = segments[segments.length - 2];
    } else {
      chosen = uri?.host ?? '';
    }
  }
  if (chosen.trim().isEmpty) chosen = 'video';
  return safeFileName('$chosen$ext');
}
