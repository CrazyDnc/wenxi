import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:asterlink/core/json.dart';
import 'package:asterlink/data/cleanup_outbox.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/domain/downloads.dart';
import 'package:asterlink/domain/models.dart';
import 'package:asterlink/download/download_manager.dart';
import 'package:asterlink/download/hls.dart';
import 'package:asterlink/download/transfer_http.dart';
import 'package:asterlink/platform/native_engine.dart';
import 'support.dart';

class _LocalHttp extends HttpOverrides {}

DownloadManager _managerFor(
  Directory root,
  StateStore store,
  TransferHttp http,
) => DownloadManager(
  store: store,
  engine: GopeedEngine(
    FakeNative(),
    store,
    Vault(store),
    Directory(p.join(root.path, 'native')),
    Directory(p.join(root.path, 'cache')),
  ),
  files: FakeFiles(Directory(p.join(root.path, 'saved'))),
  cleanups: CleanupOutbox(store, FakeHttp()),
  http: http,
  refreshSource: (_) async => throw StateError('No cloud source'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final nested in [false, true]) {
    test(
      'HLS downloads relative segments after ${nested ? 'master and media' : 'media'} redirects',
      () async {
        HttpOverrides.global = _LocalHttp();
        final root = await Directory.systemTemp.createTemp('hls-redirect-');
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final requests = <String>[];
        server.listen((request) async {
          try {
            final path = request.uri.path;
            requests.add(path);
            if (path == '/entry.m3u8') {
              request.response.statusCode = HttpStatus.found;
              request.response.headers.set(
                HttpHeaders.locationHeader,
                nested ? './dispatch/forward' : '/media/index.m3u8',
              );
            } else if (path == '/dispatch/forward') {
              request.response.statusCode = HttpStatus.found;
              request.response.headers.set(
                HttpHeaders.locationHeader,
                '../master/index.m3u8',
              );
            } else if (path == '/master/index.m3u8') {
              request.response.headers.contentType = ContentType(
                'application',
                'vnd.apple.mpegurl',
              );
              request.response.write(
                '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\n../variant.m3u8\n',
              );
            } else if (path == '/variant.m3u8') {
              request.response.statusCode = HttpStatus.temporaryRedirect;
              request.response.headers.set(
                HttpHeaders.locationHeader,
                '/media/index.m3u8?signature=local-test',
              );
            } else if (path == '/media/index.m3u8') {
              request.response.headers.contentType = ContentType(
                'application',
                'vnd.apple.mpegurl',
              );
              request.response.write(
                '#EXTM3U\n#EXT-X-TARGETDURATION:4\n'
                '#EXTINF:4,\npart.ts\n#EXTINF:4,\n../last.ts\n#EXT-X-ENDLIST\n',
              );
            } else if (path == '/media/part.ts') {
              request.response.add([1, 2, 3]);
            } else if (path == '/last.ts') {
              request.response.add([4, 5, 6]);
            } else {
              request.response.statusCode = HttpStatus.notFound;
            }
          } finally {
            await request.response.close();
          }
        });
        final store = StateStore.memory({
          'settings': {'retries': 0},
        });
        final native = FakeNative();
        final http = TransferHttp();
        final manager = DownloadManager(
          store: store,
          engine: GopeedEngine(
            native,
            store,
            Vault(store),
            Directory(p.join(root.path, 'native')),
            Directory(p.join(root.path, 'cache')),
          ),
          files: FakeFiles(Directory(p.join(root.path, 'saved'))),
          cleanups: CleanupOutbox(store, FakeHttp()),
          http: http,
          refreshSource: (_) async => throw StateError('No cloud source'),
        );
        addTearDown(() async {
          await manager.close();
          manager.dispose();
          http.dio.close(force: true);
          await server.close(force: true);
          await root.delete(recursive: true);
          HttpOverrides.global = null;
        });
        await manager.initialize();
        final id = await manager.enqueue(
          DownloadSpec(
            url: 'http://127.0.0.1:${server.port}/entry.m3u8',
            fileName: 'movie.m3u8',
          ),
        );
        await until(
          () => !manager.task(id)!.active && manager.activeCount == 0,
        );
        final task = manager.task(id)!;
        expect(task.status, DownloadStatus.completed, reason: task.error);
        expect(await File(task.savedPath!).readAsBytes(), [1, 2, 3, 4, 5, 6]);
        expect(task.spec.fileName, 'movie.ts');
        expect(requests, containsAll(['/media/part.ts', '/last.ts']));
        expect(requests, isNot(contains('/part.ts')));
        expect(native.begins, isEmpty);
      },
    );
  }

  test(
    'HLS probe recognizes a playlist extension on the final redirect',
    () async {
      HttpOverrides.global = _LocalHttp();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        if (request.uri.path == '/download') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            '/asset/list.m3u8',
          );
        } else {
          request.response.headers.contentType = ContentType.binary;
          request.response.write(
            '#EXTM3U\n#EXTINF:1,\npart.ts\n#EXT-X-ENDLIST\n',
          );
        }
        await request.response.close();
      });
      final http = TransferHttp();
      addTearDown(() async {
        http.dio.close(force: true);
        await server.close(force: true);
        HttpOverrides.global = null;
      });
      final result = await http.probe(
        'http://127.0.0.1:${server.port}/download',
        {},
      );
      expect(result.hls, isTrue);
    },
  );

  test(
    'HLS refuses a separate audio track when AUDIO is the first attribute',
    () {
      expect(
        () => HlsPlaylist.choose(
          'https://example.com/master.m3u8',
          '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="audio.m3u8"\n'
              '#EXT-X-STREAM-INF:AUDIO="a",BANDWIDTH=1000\nvideo.m3u8\n',
        ),
        throwsA(isA<AppException>()),
      );
    },
  );

  test(
    'HLS variant selection distinguishes BANDWIDTH from AVERAGE-BANDWIDTH',
    () {
      expect(
        HlsPlaylist.choose(
          'https://example.com/master.m3u8',
          '#EXTM3U\n#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=900,BANDWIDTH=2000\nfirst.m3u8\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=1500\nsecond.m3u8\n',
        ),
        'https://example.com/first.m3u8',
      );
    },
  );

  test('HLS media parses AES-128 with default IV from the media sequence', () {
    final media = HlsPlaylist.media(
      'https://example.com/v/index.m3u8',
      '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:5\n'
      '#EXT-X-KEY:METHOD=AES-128,URI="enc.key"\n'
      '#EXTINF:4,\na.ts\n#EXTINF:4,\nb.ts\n#EXT-X-ENDLIST\n',
    );
    expect(media.urls, [
      'https://example.com/v/a.ts',
      'https://example.com/v/b.ts',
    ]);
    expect(media.segments[0].key!.uri, 'https://example.com/v/enc.key');
    expect(media.segments[0].key!.iv.sublist(12), [0, 0, 0, 5]);
    expect(media.segments[1].key!.iv.sublist(12), [0, 0, 0, 6]);
    expect(media.fragmentedMp4, isFalse);
  });

  test('HLS media parses an explicit IV and key rotation with NONE reset', () {
    final media = HlsPlaylist.media(
      'https://example.com/index.m3u8',
      '#EXTM3U\n'
      '#EXT-X-KEY:METHOD=AES-128,URI="k0.key",IV=0x000102030405060708090a0b0c0d0e0f\n'
      '#EXTINF:4,\na.ts\n'
      '#EXT-X-KEY:METHOD=NONE\n'
      '#EXTINF:4,\nb.ts\n'
      '#EXT-X-KEY:METHOD=AES-128,URI="k1.key"\n'
      '#EXTINF:4,\nc.ts\n#EXT-X-ENDLIST\n',
    );
    expect(media.segments[0].key!.uri, 'https://example.com/k0.key');
    expect(
      media.segments[0].key!.iv,
      Uint8List.fromList(List.generate(16, (i) => i)),
    );
    expect(media.segments[1].key, isNull);
    expect(media.segments[2].key!.uri, 'https://example.com/k1.key');
    expect(media.segments[2].key!.iv.sublist(12), [0, 0, 0, 2]);
  });

  test('HLS media encrypts the fMP4 init segment with its preceding key', () {
    final media = HlsPlaylist.media(
      'https://example.com/index.m3u8',
      '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="k.key"\n'
      '#EXT-X-MAP:URI="init.mp4"\n'
      '#EXTINF:4,\na.m4s\n#EXT-X-ENDLIST\n',
    );
    expect(media.fragmentedMp4, isTrue);
    expect(media.segments[0].url, 'https://example.com/init.mp4');
    expect(media.segments[0].key!.uri, 'https://example.com/k.key');
    expect(media.segments[1].url, 'https://example.com/a.m4s');
    expect(media.segments[1].key, isNotNull);
  });

  test('HLS rejects SAMPLE-AES, DRM key formats and session keys', () {
    expect(
      () => HlsPlaylist.media(
        'https://example.com/i.m3u8',
        '#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="k"\n'
        '#EXTINF:1,\na.ts\n#EXT-X-ENDLIST\n',
      ),
      throwsA(
        isA<AppException>().having(
          (e) => e.message,
          'message',
          contains('SAMPLE-AES'),
        ),
      ),
    );
    expect(
      () => HlsPlaylist.media(
        'https://example.com/i.m3u8',
        '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="k",'
        'KEYFORMAT="com.apple.streamingkeydelivery"\n'
        '#EXTINF:1,\na.ts\n#EXT-X-ENDLIST\n',
      ),
      throwsA(
        isA<AppException>().having(
          (e) => e.message,
          'message',
          contains('DRM'),
        ),
      ),
    );
    expect(
      () => HlsPlaylist.choose(
        'https://example.com/m.m3u8',
        '#EXTM3U\n#EXT-X-SESSION-KEY:METHOD=AES-128,URI="k"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1\nv.m3u8\n',
      ),
      throwsA(isA<AppException>()),
    );
  });

  test('HLS choose accepts an AES-128 master and selects the top variant', () {
    expect(
      HlsPlaylist.choose(
        'https://example.com/m.m3u8',
        '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="k"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=100\nlow.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=900\nhigh.m3u8\n',
      ),
      'https://example.com/high.m3u8',
    );
  });

  test(
    'HLS resume migrates a legacy signed-URL fingerprint instead of restarting',
    () async {
      HttpOverrides.global = _LocalHttp();
      final root = await Directory.systemTemp.createTemp('hls-legacy-');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final a = List<int>.generate(2000, (i) => i % 251);
      final b = List<int>.generate(1500, (i) => (i * 13) % 256);
      var firstRequests = 0;
      var failSecond = true;
      server.listen((request) async {
        try {
          final path = request.uri.path;
          if (path == '/index.m3u8') {
            request.response.write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:4\n'
              '#EXTINF:4,\na.ts\n#EXTINF:4,\nb.ts\n#EXT-X-ENDLIST\n',
            );
          } else if (path == '/a.ts') {
            firstRequests++;
            request.response.add(a);
          } else if (path == '/b.ts') {
            if (failSecond) {
              request.response.statusCode = HttpStatus.serviceUnavailable;
            } else {
              request.response.add(b);
            }
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
        } finally {
          await request.response.close();
        }
      });
      final store = StateStore.memory({'settings': {'retries': 0}});
      var http = TransferHttp();
      var manager = _managerFor(root, store, http);
      addTearDown(() async {
        await manager.close();
        manager.dispose();
        http.dio.close(force: true);
        await server.close(force: true);
        await root.delete(recursive: true);
        HttpOverrides.global = null;
      });
      await manager.initialize();
      final id = await manager.enqueue(
        DownloadSpec(
          url: 'http://127.0.0.1:${server.port}/index.m3u8',
          fileName: 'movie.m3u8',
        ),
      );
      await until(
        () => !manager.task(id)!.active && manager.activeCount == 0,
      );
      expect(manager.task(id)!.status, DownloadStatus.failed);
      expect(manager.task(id)!.hls.integer('index'), 1);
      expect(firstRequests, 1);

      // Rewrite the saved checkpoint into the version 1 shape: no version
      // marker and a fingerprint hashed from the old signed segment URLs.
      final data =
          jsonDecode(jsonEncode(store.data)) as Map<String, dynamic>;
      final tasks = data['tasks'] as List;
      final legacy = Map<String, dynamic>.from(tasks.single as Map);
      final hls = Map<String, dynamic>.from(legacy['hls'] as Map);
      hls.remove('version');
      hls['fingerprint'] = 'a' * 64;
      legacy['hls'] = hls;
      data['tasks'] = [legacy];
      await manager.close();
      manager.dispose();
      http.dio.close(force: true);
      store.dispose();

      final restored = StateStore.memory(data);
      http = TransferHttp();
      manager = _managerFor(root, restored, http);
      await manager.initialize();
      expect(manager.task(id)!.status, DownloadStatus.failed);
      expect(manager.task(id)!.hls.integer('index'), 1);
      failSecond = false;
      await manager.resume(id);
      await until(
        () => !manager.task(id)!.active && manager.activeCount == 0,
      );
      final task = manager.task(id)!;
      expect(task.status, DownloadStatus.completed, reason: task.error);
      expect(await File(task.savedPath!).readAsBytes(), [...a, ...b]);
      expect(firstRequests, 1);
      expect(task.hls.integer('version'), 2);
    },
  );

  test('HLS fingerprint ignores rotating signatures in segment URLs', () {
    final first = HlsPlaylist.media(
      'https://cdn.example/v/index.m3u8',
      '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="sign-1.key",'
      'IV=0x00000000000000000000000000000001\n'
      '#EXTINF:4,\nseg-1.ts\n#EXT-X-ENDLIST\n',
    );
    final second = HlsPlaylist.media(
      'https://cdn.example/v/index.m3u8',
      '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="sign-2.key",'
      'IV=0x00000000000000000000000000000001\n'
      '#EXTINF:4,\nseg-2.ts\n#EXT-X-ENDLIST\n',
    );
    expect(
      hlsFingerprint('https://cdn.example/v/index.m3u8', first),
      hlsFingerprint('https://cdn.example/v/index.m3u8', second),
    );
    final otherIv = HlsPlaylist.media(
      'https://cdn.example/v/index.m3u8',
      '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="sign-1.key",'
      'IV=0x00000000000000000000000000000002\n'
      '#EXTINF:4,\nseg-1.ts\n#EXT-X-ENDLIST\n',
    );
    expect(
      hlsFingerprint('https://cdn.example/v/index.m3u8', first),
      isNot(hlsFingerprint('https://cdn.example/v/index.m3u8', otherIv)),
    );
  });

  test(
    'HLS resume keeps progress when the playlist re-signs segment URLs',
    () async {
      HttpOverrides.global = _LocalHttp();
      final root = await Directory.systemTemp.createTemp('hls-rotate-');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final a = List<int>.generate(2000, (i) => i % 251);
      final b = List<int>.generate(1500, (i) => (i * 13) % 256);
      var generation = 0;
      var firstRequests = 0;
      var secondRequests = 0;
      var failSecond = true;
      server.listen((request) async {
        try {
          final path = request.uri.path;
          if (path == '/index.m3u8') {
            generation++;
            request.response.write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:4\n'
              '#EXTINF:4,\na-$generation.ts\n'
              '#EXTINF:4,\nb-$generation.ts\n#EXT-X-ENDLIST\n',
            );
          } else if (path == '/a-$generation.ts') {
            firstRequests++;
            request.response.add(a);
          } else if (path == '/b-$generation.ts') {
            secondRequests++;
            if (failSecond) {
              request.response.statusCode = HttpStatus.serviceUnavailable;
            } else {
              request.response.add(b);
            }
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
        } finally {
          await request.response.close();
        }
      });
      final store = StateStore.memory({'settings': {'retries': 0}});
      final http = TransferHttp();
      final manager = DownloadManager(
        store: store,
        engine: GopeedEngine(
          FakeNative(),
          store,
          Vault(store),
          Directory(p.join(root.path, 'native')),
          Directory(p.join(root.path, 'cache')),
        ),
        files: FakeFiles(Directory(p.join(root.path, 'saved'))),
        cleanups: CleanupOutbox(store, FakeHttp()),
        http: http,
        refreshSource: (_) async => throw StateError('No cloud source'),
      );
      addTearDown(() async {
        await manager.close();
        manager.dispose();
        http.dio.close(force: true);
        await server.close(force: true);
        await root.delete(recursive: true);
        HttpOverrides.global = null;
      });
      await manager.initialize();
      final id = await manager.enqueue(
        DownloadSpec(
          url: 'http://127.0.0.1:${server.port}/index.m3u8',
          fileName: 'movie.m3u8',
        ),
      );
      await until(
        () => !manager.task(id)!.active && manager.activeCount == 0,
      );
      var task = manager.task(id)!;
      expect(task.status, DownloadStatus.failed);
      expect(task.hls.integer('index'), 1);
      expect(firstRequests, 1);
      final before = task.hls.str('fingerprint');

      failSecond = false;
      await manager.resume(id);
      await until(
        () => !manager.task(id)!.active && manager.activeCount == 0,
      );
      task = manager.task(id)!;
      expect(task.status, DownloadStatus.completed, reason: task.error);
      expect(await File(task.savedPath!).readAsBytes(), [...a, ...b]);
      expect(firstRequests, 1);
      expect(secondRequests, 2);
      expect(task.hls.str('fingerprint'), before);
      expect(task.hls.integer('version'), 2);
    },
  );
}
