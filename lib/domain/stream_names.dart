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

/// A sniffed manifest with the page context captured for it.
class StreamNamingInput {
  const StreamNamingInput(this.url, {this.pageTitle, this.pageUrl});
  final String url;
  final String? pageTitle;
  final String? pageUrl;
}

/// Path segments too generic to tell two streams apart.
const _genericQualifier = {
  'index',
  'main',
  'home',
  'watch',
  'play',
  'detail',
  'hls',
  'dash',
  'vod',
  'video',
  'videos',
  'stream',
  'streams',
  'media',
  'playlist',
  'playlists',
  'live',
  'mp4',
  'm3u8',
  'mpd',
};

String? _urlQualifier(String? raw) {
  final value = (raw ?? '').trim();
  if (value.isEmpty || _genericQualifier.contains(value.toLowerCase())) {
    return null;
  }
  final cleaned = safeFileName(value);
  return cleaned.isEmpty ? null : cleaned;
}

/// The nearest meaningful path segment before the manifest file, e.g. the
/// `1` in `.../hg-20837/1/index.m3u8`.
String? _streamUrlQualifier(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  final segments = uri.pathSegments.where((s) => s.trim().isNotEmpty).toList();
  var end = segments.length;
  if (end > 0 && isStreamUrl(url)) end--;
  for (var i = end - 1; i >= 0; i--) {
    final qualifier = _urlQualifier(segments[i]);
    if (qualifier != null) return qualifier;
  }
  return null;
}

/// The page URL's last non-generic path segment (without its extension), or
/// its host, as a fallback when the manifest paths themselves are identical.
String? _pageUrlQualifier(String? pageUrl) {
  final uri = Uri.tryParse((pageUrl ?? '').trim());
  if (uri == null || uri.host.isEmpty) return null;
  final segments = uri.pathSegments.where((s) => s.trim().isNotEmpty).toList();
  for (var i = segments.length - 1; i >= 0; i--) {
    final raw = segments[i];
    final dot = raw.lastIndexOf('.');
    final qualifier = _urlQualifier(dot > 0 ? raw.substring(0, dot) : raw);
    if (qualifier != null) return qualifier;
  }
  return _urlQualifier(uri.host);
}

String _withQualifier(String base, String qualifier) {
  final dot = base.lastIndexOf('.');
  final stem = dot > 0 ? base.substring(0, dot) : base;
  final ext = dot > 0 ? base.substring(dot) : '';
  return safeFileName('$stem - $qualifier$ext');
}

String _numberedName(String base, Set<String> taken) {
  final dot = base.lastIndexOf('.');
  final stem = dot > 0 ? base.substring(0, dot) : base;
  final ext = dot > 0 ? base.substring(dot) : '';
  for (var index = 2; ; index++) {
    final candidate = safeFileName('$stem ($index)$ext');
    if (taken.add(candidate.toLowerCase())) return candidate;
  }
}

/// Suggests a distinct default name for each sniffed stream, keeping their
/// order. Streams that would share a name (for example several `index.m3u8`
/// entries on one page) are first told apart by the meaningful path segment
/// before the manifest file (`Title - 1.m3u8`, `Title - 2.m3u8`), then by the
/// page URL, and finally by `name (2)`, `name (3)` … before the extension.
List<String> streamSuggestedNames(Iterable<StreamNamingInput> streams) {
  final inputs = streams.toList(growable: false);
  final bases = [
    for (final input in inputs)
      streamSuggestedName(input.url, pageTitle: input.pageTitle),
  ];
  final counts = <String, int>{};
  for (final base in bases) {
    final key = base.toLowerCase();
    counts[key] = (counts[key] ?? 0) + 1;
  }
  final taken = <String>{};
  final names = List<String?>.filled(inputs.length, null);
  // Keep unconflicted names first so a generated qualifier can never take a
  // name another stream already owns.
  for (var i = 0; i < inputs.length; i++) {
    final base = bases[i];
    final key = base.toLowerCase();
    if (counts[key] == 1 && taken.add(key)) names[i] = base;
  }
  for (var i = 0; i < inputs.length; i++) {
    if (names[i] != null) continue;
    final base = bases[i];
    for (final qualifier in [
      _streamUrlQualifier(inputs[i].url),
      _pageUrlQualifier(inputs[i].pageUrl),
    ]) {
      if (qualifier == null) continue;
      final candidate = _withQualifier(base, qualifier);
      if (taken.add(candidate.toLowerCase())) {
        names[i] = candidate;
        break;
      }
    }
    if (names[i] == null) {
      names[i] = taken.add(base.toLowerCase())
          ? base
          : _numberedName(base, taken);
    }
  }
  return [for (final name in names) name!];
}
