import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/json.dart';

/// AES-128 key reference for one segment. [iv] is always resolved by the
/// parser: the explicit playlist IV, or the segment's media sequence number
/// encoded as 16 big-endian bytes when the playlist omits IV (RFC 8216 §5.2).
class HlsKey {
  const HlsKey(this.uri, this.iv);
  final String uri;
  final Uint8List iv;
}

class HlsSegment {
  const HlsSegment(this.url, this.key);
  final String url;

  /// Null for clear segments; set for AES-128 encrypted ones.
  final HlsKey? key;
}

class HlsMedia {
  const HlsMedia(this.segments, this.fragmentedMp4);
  final List<HlsSegment> segments;
  final bool fragmentedMp4;
  List<String> get urls => [for (final segment in segments) segment.url];
}

class HlsPlaylist {
  static final _attributes = RegExp(r'(?:^|,)([A-Z0-9-]+)=("[^"]*"|[^,]*)');

  static String? _attribute(String tag, String name) {
    final value = tag.substring(tag.indexOf(':') + 1);
    for (final match in _attributes.allMatches(value)) {
      if (match.group(1) != name) continue;
      final attribute = match.group(2)!;
      return attribute.length >= 2 &&
              attribute.startsWith('"') &&
              attribute.endsWith('"')
          ? attribute.substring(1, attribute.length - 1)
          : attribute;
    }
    return null;
  }

  static void validateEncryption(String text) {
    for (final line in text.split('\n').map((l) => l.trim())) {
      if (line.startsWith('#EXT-X-SESSION-KEY')) {
        require(
          _attribute(line, 'METHOD') == 'NONE',
          '暂不支持会话级加密清单，请使用在线播放',
        );
      } else if (line.startsWith('#EXT-X-KEY:')) {
        final method = _attribute(line, 'METHOD');
        require(
          method == 'NONE' || method == 'AES-128',
          '暂不支持 ${method ?? '未知'} 加密方式，请使用在线播放',
        );
      }
    }
  }

  static String resolve(String base, String ref) {
    final uri = Uri.parse(base).resolve(ref);
    require(
      {'http', 'https'}.contains(uri.scheme) &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty,
      '播放列表含无效分片地址',
    );
    return uri.toString();
  }

  static String choose(String base, String text) {
    validateEncryption(text);
    final lines = text.split('\n').map((l) => l.trim()).toList();
    var best = -1, result = base;
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].startsWith('#EXT-X-STREAM-INF:')) continue;
      require(_attribute(lines[i], 'AUDIO') == null, '此视频使用独立音轨，请使用在线播放');
      final bandwidth =
          int.tryParse(_attribute(lines[i], 'BANDWIDTH') ?? '') ?? 0;
      final path = lines
          .skip(i + 1)
          .where((l) => l.isNotEmpty && !l.startsWith('#'))
          .firstOrNull;
      if (path != null && bandwidth > best) {
        best = bandwidth;
        result = resolve(base, path);
      }
    }
    return result;
  }

  static HlsMedia media(String base, String text) {
    require(text.trimLeft().startsWith('#EXTM3U'), '播放列表格式错误');
    final lines = text.split('\n').map((l) => l.trim()).toList();
    validateEncryption(text);
    require(
      !text.contains('#EXT-X-BYTERANGE') && !text.contains('BYTERANGE='),
      '暂不支持此分片范围格式，请使用在线播放',
    );
    require(text.contains('#EXT-X-ENDLIST'), '直播流无法保存为完整文件，请使用在线播放');
    final maps = RegExp(
      r'#EXT-X-MAP:[^\n]*URI="([^"]+)"',
    ).allMatches(text).toList();
    require(maps.length <= 1, '此视频包含多个初始化分片，请使用在线播放');

    var sequence = 0;
    var encrypted = false;
    String? keyUri;
    Uint8List? keyIv;
    // The key state applies to every following segment until the next KEY
    // line; METHOD=NONE resets it to clear. IV defaults to the running media
    // sequence number, which only advances on media segments (not the MAP).
    HlsKey? currentKey() => encrypted
        ? HlsKey(keyUri!, keyIv ?? _sequenceIv(sequence))
        : null;
    String? mapUrl;
    HlsKey? mapKey;
    final segments = <HlsSegment>[];
    for (final line in lines) {
      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        final value = int.tryParse(line.substring(line.indexOf(':') + 1).trim());
        require(value != null && value >= 0, '播放列表分片序号无效');
        sequence = value!;
      } else if (line.startsWith('#EXT-X-KEY:')) {
        if (_attribute(line, 'METHOD') == 'NONE') {
          encrypted = false;
          keyUri = null;
          keyIv = null;
          continue;
        }
        final format = _attribute(line, 'KEYFORMAT') ?? 'identity';
        require(format == 'identity', '此视频使用 DRM 密钥格式，请使用在线播放');
        final uri = _attribute(line, 'URI');
        require(uri != null && uri.isNotEmpty, '加密清单缺少密钥地址');
        final ivText = _attribute(line, 'IV');
        encrypted = true;
        keyUri = resolve(base, uri!);
        keyIv = ivText == null ? null : _parseIv(ivText);
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final uri = _attribute(line, 'URI');
        require(uri != null && uri.isNotEmpty, '初始化分片地址无效');
        mapUrl = resolve(base, uri!);
        mapKey = currentKey();
      } else if (line.isNotEmpty && !line.startsWith('#')) {
        segments.add(HlsSegment(resolve(base, line), currentKey()));
        sequence++;
      }
    }
    if (mapUrl != null) segments.insert(0, HlsSegment(mapUrl, mapKey));
    require(segments.isNotEmpty && segments.length <= 100000, '视频分片数量无效');
    return HlsMedia(segments, maps.isNotEmpty);
  }

  static Uint8List _parseIv(String text) {
    final hex = (text.startsWith('0x') || text.startsWith('0X'))
        ? text.substring(2)
        : text;
    require(
      RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(hex),
      '播放列表 IV 格式无效',
    );
    return Uint8List.fromList([
      for (var i = 0; i < 16; i++)
        int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16),
    ]);
  }

  static Uint8List _sequenceIv(int sequence) {
    final iv = Uint8List(16);
    var value = sequence;
    for (var i = 15; i >= 0 && value > 0; i--) {
      iv[i] = value & 0xff;
      value >>= 8;
    }
    return iv;
  }
}

/// Stable digest of a media playlist for deciding whether a paused download
/// can continue from its saved segment index.
///
/// Origins commonly re-sign every media and key URL on each playlist fetch
/// (a fresh path token or query signature). The signed URLs differ while the
/// media does not, so URLs are reduced to their stable shape: scheme, host,
/// directory and file extension. Query strings and fragments, where tokens
/// usually live, are deliberately left out. The segment order, IVs and the
/// container shape still identify the playlist content.
String hlsFingerprint(String playlistUrl, HlsMedia media) {
  String shape(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return value;
    final path = uri.path;
    final slash = path.lastIndexOf('/');
    final name = slash >= 0 ? path.substring(slash + 1) : path;
    final dot = name.lastIndexOf('.');
    final extension = dot > 0 ? name.substring(dot).toLowerCase() : '';
    final directory = slash >= 0 ? path.substring(0, slash + 1) : '';
    final port = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.scheme}://${uri.host}$port$directory*$extension';
  }

  return sha256
      .convert(
        utf8.encode(
          jsonEncode([
            shape(playlistUrl),
            media.fragmentedMp4,
            for (final segment in media.segments)
              [
                shape(segment.url),
                if (segment.key != null)
                  [shape(segment.key!.uri), segment.key!.iv],
              ],
          ]),
        ),
      )
      .toString();
}
