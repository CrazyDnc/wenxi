import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:asterlink/core/json.dart';
import 'package:asterlink/data/cleanup_outbox.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/domain/downloads.dart';
import 'package:asterlink/domain/models.dart';
import 'package:asterlink/download/download_manager.dart';
import 'package:asterlink/download/transfer_http.dart';
import 'package:asterlink/platform/native_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart';

import 'support.dart';

class _LocalHttp extends HttpOverrides {}

Uint8List _encrypt(Uint8List key, Uint8List iv, List<int> data) {
  final cipher =
      PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
        ..init(
          true,
          PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
            ParametersWithIV(KeyParameter(key), iv),
            null,
          ),
        );
  return cipher.process(Uint8List.fromList(data));
}

Uint8List _seqIv(int sequence) {
  final iv = Uint8List(16);
  var value = sequence;
  for (var i = 15; i >= 0 && value > 0; i--) {
    iv[i] = value & 0xff;
    value >>= 8;
  }
  return iv;
}

DownloadManager _manager(Directory root, StateStore store, TransferHttp http) =>
    DownloadManager(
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

  test('encrypted HLS decrypts with the default sequence IV and caches the key',
      () async {
    HttpOverrides.global = _LocalHttp();
    final root = await Directory.systemTemp.createTemp('hls-enc-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final key = Uint8List.fromList(List.generate(16, (i) => i + 1));
    final a = Uint8List.fromList(List.generate(300, (i) => i % 251));
    final b = Uint8List.fromList(List.generate(200, (i) => (i * 7) % 256));
    final ctA = _encrypt(key, _seqIv(1), a);
    final ctB = _encrypt(key, _seqIv(2), b);
    var keyRequests = 0;
    server.listen((request) async {
      final path = request.uri.path;
      if (path == '/index.m3u8') {
        request.response.write(
          '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:1\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="enc.key"\n'
          '#EXTINF:4,\na.ts\n#EXTINF:4,\nb.ts\n#EXT-X-ENDLIST\n',
        );
      } else if (path == '/enc.key') {
        keyRequests++;
        request.response.add(key);
      } else if (path == '/a.ts') {
        request.response.add(ctA);
      } else if (path == '/b.ts') {
        request.response.add(ctB);
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    final store = StateStore.memory({'settings': {'retries': 0}});
    final http = TransferHttp();
    final manager = _manager(root, store, http);
    addTearDown(() async {
      await manager.close();
      manager.dispose();
      http.dio.close(force: true);
      await server.close(force: true);
      await root.delete(recursive: true);
      HttpOverrides.global = null;
    });
    await manager.initialize();
    final id = await manager.enqueue(DownloadSpec(
      url: 'http://127.0.0.1:${server.port}/index.m3u8',
      fileName: 'movie.m3u8',
    ));
    await until(() => !manager.task(id)!.active && manager.activeCount == 0);
    final task = manager.task(id)!;
    expect(task.status, DownloadStatus.completed, reason: task.error);
    expect(task.spec.fileName, 'movie.ts');
    expect(await File(task.savedPath!).readAsBytes(), [...a, ...b]);
    expect(keyRequests, 1);
  });

  test('key rotation fetches each key once and decrypts every segment',
      () async {
    HttpOverrides.global = _LocalHttp();
    final root = await Directory.systemTemp.createTemp('hls-rot-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final k0 = Uint8List.fromList(List.generate(16, (i) => i));
    final k1 = Uint8List.fromList(List.generate(16, (i) => 255 - i));
    final iv0 = _seqIv(9);
    final iv1 = Uint8List.fromList(List.generate(16, (i) => i * 3 % 256));
    final a = Uint8List.fromList(List.generate(120, (i) => i % 256));
    final b = Uint8List.fromList(List.generate(80, (i) => (i * 5) % 256));
    final ctA = _encrypt(k0, iv0, a);
    final ctB = _encrypt(k1, iv1, b);
    final keyRequests = <String>[];
    server.listen((request) async {
      final path = request.uri.path;
      if (path == '/index.m3u8') {
        request.response.write(
          '#EXTM3U\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="k0.key",IV=0x${iv0.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}\n'
          '#EXTINF:4,\na.ts\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="k1.key",IV=0x${iv1.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}\n'
          '#EXTINF:4,\nb.ts\n#EXT-X-ENDLIST\n',
        );
      } else if (path == '/k0.key' || path == '/k1.key') {
        keyRequests.add(path);
        request.response.add(path == '/k0.key' ? k0 : k1);
      } else if (path == '/a.ts') {
        request.response.add(ctA);
      } else if (path == '/b.ts') {
        request.response.add(ctB);
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    final store = StateStore.memory({'settings': {'retries': 0}});
    final http = TransferHttp();
    final manager = _manager(root, store, http);
    addTearDown(() async {
      await manager.close();
      manager.dispose();
      http.dio.close(force: true);
      await server.close(force: true);
      await root.delete(recursive: true);
      HttpOverrides.global = null;
    });
    await manager.initialize();
    final id = await manager.enqueue(DownloadSpec(
      url: 'http://127.0.0.1:${server.port}/index.m3u8',
      fileName: 'movie.m3u8',
    ));
    await until(() => !manager.task(id)!.active && manager.activeCount == 0);
    final task = manager.task(id)!;
    expect(task.status, DownloadStatus.completed, reason: task.error);
    expect(await File(task.savedPath!).readAsBytes(), [...a, ...b]);
    expect(keyRequests, ['/k0.key', '/k1.key']);
  });

  test('a retryable key failure is retried within the segment attempt',
      () async {
    HttpOverrides.global = _LocalHttp();
    final root = await Directory.systemTemp.createTemp('hls-keyretry-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final key = Uint8List.fromList(List.generate(16, (i) => i + 7));
    final a = Uint8List.fromList(List.generate(150, (i) => i % 256));
    final ctA = _encrypt(key, _seqIv(0), a);
    var keyAttempts = 0;
    server.listen((request) async {
      final path = request.uri.path;
      if (path == '/index.m3u8') {
        request.response.write(
          '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="enc.key"\n'
          '#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n',
        );
      } else if (path == '/enc.key') {
        keyAttempts++;
        if (keyAttempts == 1) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
        } else {
          request.response.add(key);
        }
      } else if (path == '/a.ts') {
        request.response.add(ctA);
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    final store = StateStore.memory({'settings': {'retries': 1}});
    final http = TransferHttp();
    final manager = _manager(root, store, http);
    addTearDown(() async {
      await manager.close();
      manager.dispose();
      http.dio.close(force: true);
      await server.close(force: true);
      await root.delete(recursive: true);
      HttpOverrides.global = null;
    });
    await manager.initialize();
    final id = await manager.enqueue(DownloadSpec(
      url: 'http://127.0.0.1:${server.port}/index.m3u8',
      fileName: 'movie.m3u8',
    ));
    await until(() => !manager.task(id)!.active && manager.activeCount == 0);
    final task = manager.task(id)!;
    expect(task.status, DownloadStatus.completed, reason: task.error);
    expect(await File(task.savedPath!).readAsBytes(), a);
    expect(keyAttempts, 2);
  });

  test('pause and resume keeps decrypted segment boundaries', () async {
    HttpOverrides.global = _LocalHttp();
    final root = await Directory.systemTemp.createTemp('hls-encpause-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final key = Uint8List.fromList(List.generate(16, (i) => i + 3));
    final a = Uint8List.fromList(List.generate(240, (i) => i % 256));
    final b = Uint8List.fromList(List.generate(160, (i) => (i * 11) % 256));
    final ctA = _encrypt(key, _seqIv(1), a);
    final ctB = _encrypt(key, _seqIv(2), b);
    final gate = Completer<void>();
    var firstRequests = 0;
    server.listen((request) async {
      final path = request.uri.path;
      if (path == '/index.m3u8') {
        request.response.write(
          '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:1\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="enc.key"\n'
          '#EXTINF:4,\na.ts\n#EXTINF:4,\nb.ts\n#EXT-X-ENDLIST\n',
        );
      } else if (path == '/enc.key') {
        request.response.add(key);
      } else if (path == '/a.ts') {
        firstRequests++;
        request.response.add(ctA);
      } else if (path == '/b.ts') {
        await gate.future;
        request.response.add(ctB);
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    final store = StateStore.memory({'settings': {'retries': 0}});
    final http = TransferHttp();
    final manager = _manager(root, store, http);
    addTearDown(() async {
      await manager.close();
      manager.dispose();
      http.dio.close(force: true);
      await server.close(force: true);
      await root.delete(recursive: true);
      HttpOverrides.global = null;
    });
    await manager.initialize();
    final id = await manager.enqueue(DownloadSpec(
      url: 'http://127.0.0.1:${server.port}/index.m3u8',
      fileName: 'movie.m3u8',
    ));
    await until(
      () =>
          manager.task(id)!.hls.integer('index') == 1 ||
          !manager.task(id)!.active,
    );
    await manager.pause(id);
    expect(manager.task(id)!.status, DownloadStatus.paused);
    expect(manager.task(id)!.hls.integer('index'), 1);
    gate.complete();
    await manager.resume(id);
    await until(() => !manager.task(id)!.active && manager.activeCount == 0);
    final task = manager.task(id)!;
    expect(task.status, DownloadStatus.completed, reason: task.error);
    expect(await File(task.savedPath!).readAsBytes(), [...a, ...b]);
    expect(firstRequests, 1);
  });
}
