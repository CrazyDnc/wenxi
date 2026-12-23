import 'dart:io';

import 'package:asterlink/app_services.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/domain/downloads.dart';
import 'package:asterlink/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'renames and moves update completed task savedPaths by path prefix',
    () async {
      final root = await Directory.systemTemp.createTemp('asterlink-retarget-');
      AppServices? services;
      try {
        DownloadTask task(String id, String savedPath) => DownloadTask(
          id: id,
          spec: DownloadSpec(
            url: 'https://example.test/$id',
            fileName: p.basename(savedPath),
          ),
          createdAt: 1,
          status: DownloadStatus.completed,
          savedPath: savedPath,
        );
        services = AppServices(
          controlEnabled: false,
          store: StateStore.memory({
            'tasks': [
              task('a', p.join(root.path, 'old', 'a.txt')).toJson(),
              task('b', p.join(root.path, 'old', 'sub', 'b.txt')).toJson(),
              task('c', p.join(root.path, 'other', 'c.txt')).toJson(),
            ],
          }),
          dataDirectory: root,
          cacheDirectory: Directory(p.join(root.path, 'cache')),
          transport: FakeNative(),
          files: FakeFiles(Directory(p.join(root.path, 'saved'))),
          http: FakeHttp(),
          platformFeatures: false,
        );
        await services.downloads.initialize();
        final changed = await services.downloads.retargetSavedPaths(
          p.join(root.path, 'old'),
          p.join(root.path, 'new'),
        );
        expect(changed, 2);
        expect(
          services.downloads.task('a')!.savedPath,
          p.join(root.path, 'new', 'a.txt'),
        );
        expect(
          services.downloads.task('b')!.savedPath,
          p.join(root.path, 'new', 'sub', 'b.txt'),
        );
        expect(
          services.downloads.task('c')!.savedPath,
          p.join(root.path, 'other', 'c.txt'),
        );
        expect(
          await services.downloads.retargetSavedPaths(
            p.join(root.path, 'missing'),
            p.join(root.path, 'new'),
          ),
          0,
        );
      } finally {
        await services?.close();
        if (await root.exists()) await root.delete(recursive: true);
      }
    },
  );
}
