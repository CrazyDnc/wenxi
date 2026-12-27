import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:asterlink/data/cleanup_outbox.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/domain/downloads.dart';
import 'package:asterlink/domain/models.dart';
import 'package:asterlink/download/download_manager.dart';
import 'package:asterlink/download/transfer_http.dart';
import 'package:asterlink/platform/native_engine.dart';

import '../../test/support.dart';

class _RealHttp extends HttpOverrides {}

/// Real-network check that the AES-128 HLS download path decrypts and merges
/// public encrypted test streams. Run explicitly (needs internet):
///   flutter test tool/diagnostics/hls_real_streams_test.dart
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (name, url, referer) in [
    (
      'mux-dev-sample-aes',
      'https://test-streams.mux.dev/bbbAES/playlists/sample_aes/index.m3u8',
      'https://test-streams.mux.dev/',
    ),
    (
      'theoplayer-bbb-encrypted',
      'https://cdn.theoplayer.com/video/big_buck_bunny_encrypted/stream-800/index.m3u8',
      'https://www.theoplayer.com/',
    ),
  ]) {
    // mux.dev's sample_aes playlist is SAMPLE-AES, which the engine intentionally
    // rejects; theoplayer's stream-800 is AES-128 with per-segment key rotation.
    final sampleAes = name == 'mux-dev-sample-aes';
    test('AES HLS stream ${sampleAes ? 'rejects SAMPLE-AES' : 'downloads and decrypts'}: $name', () async {
      HttpOverrides.global = _RealHttp();
      final root = await Directory.systemTemp.createTemp('hls-real-$name-');
      final store = StateStore.memory({'settings': {'retries': 1}});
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
        await root.delete(recursive: true);
        HttpOverrides.global = null;
      });
      await manager.initialize();
      final id = await manager.enqueue(
        DownloadSpec(
          url: url,
          fileName: '$name.m3u8',
          headers: {'Referer': referer},
        ),
      );
      await until(
        () => !manager.task(id)!.active && manager.activeCount == 0,
        timeout: Duration(seconds: sampleAes ? 60 : 600),
      );
      final task = manager.task(id)!;
      if (sampleAes) {
        expect(task.status, DownloadStatus.failed);
        expect(task.error, contains('SAMPLE-AES'));
        return;
      }
      expect(task.status, DownloadStatus.completed, reason: task.error);
      final saved = File(task.savedPath!);
      expect(await saved.exists(), isTrue);
      final bytes = await saved.readAsBytes();
      expect(bytes.length, greaterThan(10000), reason: 'decrypted output too small');
      // Decrypted MPEG-TS starts with the 0x47 sync byte.
      expect(bytes.first, 0x47, reason: 'output is not decrypted TS');
      expect(native.begins, isEmpty, reason: 'HLS must not use the native engine');
    }, timeout: Timeout(Duration(minutes: sampleAes ? 2 : 12)));
  }
}
