import 'dart:async';

import 'package:asterlink/archive/archive_errors.dart';
import 'package:asterlink/archive/archive_format.dart';
import 'package:asterlink/archive/archive_queue.dart';
import 'package:asterlink/archive/navigation_archives.dart';
import 'package:asterlink/download/navigation_transfers.dart';
import 'package:asterlink/ui/app_navigation.dart';
import 'package:asterlink/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _settle() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  test(
    'archive activity reports running, waiting and password counts',
    () async {
      final gates = <String, Completer<ArchiveTaskOutcome>>{};
      final queue = ArchiveQueue(
        run: (task, progress, onCancel) {
          final gate = Completer<ArchiveTaskOutcome>();
          gates[task.name] = gate;
          return gate.future;
        },
      );
      final archives = NavigationArchives(queue);
      addTearDown(() {
        archives.dispose();
        queue.dispose();
      });
      expect(archives.value.active, 0);
      expect(archives.value.description, '');

      final a = queue.addExtract('/tmp/a.zip');
      queue.addCompress('/tmp/b', ArchiveFormat.zip);
      await _settle();
      expect(archives.value.extracting, 1);
      expect(archives.value.waiting, 1);
      expect(archives.value.active, 2);
      expect(archives.value.description, contains('1 个解压'));
      expect(archives.value.description, contains('等待 1 个'));

      gates['a.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/a'));
      await _settle();
      expect(archives.value.extracting, 0);
      expect(archives.value.compressing, 1);
      expect(archives.value.waiting, 0);

      gates['b']!.complete(const ArchiveTaskOutcome(path: '/tmp/b.zip'));
      await _settle();
      expect(archives.value.active, 0);
      expect(archives.value.completion, 1);
      expect(a.status, ArchiveTaskStatus.done);
    },
  );

  test(
    'progress aggregates the running batch and completion needs success',
    () async {
      final gates = <String, Completer<ArchiveTaskOutcome>>{};
      void Function(ArchiveTaskProgress)? reportA;
      final queue = ArchiveQueue(
        concurrency: 2,
        run: (task, progress, onCancel) {
          final gate = Completer<ArchiveTaskOutcome>();
          gates[task.name] = gate;
          if (task.name == 'a.zip') reportA = progress;
          return gate.future;
        },
      );
      final archives = NavigationArchives(queue);
      addTearDown(() {
        archives.dispose();
        queue.dispose();
      });

      queue.addExtract('/tmp/a.zip');
      final b = queue.addExtract('/tmp/b.zip');
      await _settle();
      // Preparing workers have no declared size yet: unknown-length ring.
      expect(archives.value.progress, -1);
      reportA!(
        const ArchiveTaskProgress(
          filesDone: 1,
          filesTotal: 4,
          bytesDone: 5,
          bytesTotal: 20,
          currentName: 'a.txt',
        ),
      );
      await _settle();
      expect(archives.value.progress, -1);

      gates['b.zip']!.completeError(Exception('disk full'));
      await _settle();
      expect(archives.value.active, 1);
      // b failed: finishing a afterwards must not pulse completion.
      gates['a.zip']!.complete(const ArchiveTaskOutcome(path: '/tmp/a'));
      await _settle();
      expect(archives.value.active, 0);
      expect(archives.value.completion, 0);
      expect(b.status, ArchiveTaskStatus.failed);
    },
  );

  test('password-waiting tasks count as active without a runner', () async {
    final queue = ArchiveQueue(
      run: (task, progress, onCancel) async {
        throw const ArchivePasswordException('密码不正确');
      },
    );
    final archives = NavigationArchives(queue);
    addTearDown(() {
      archives.dispose();
      queue.dispose();
    });
    final task = queue.addExtract('/tmp/a.zip', password: 'wrong');
    await _settle();
    expect(task.status, ArchiveTaskStatus.needsPassword);
    expect(archives.value.passwords, 1);
    expect(archives.value.active, 1);
    expect(archives.value.description, contains('需要密码 1 个'));
    expect(archives.value.completion, 0);
  });

  testWidgets(
    'files navigation item shows the archive ring, badge and completion',
    (tester) async {
      final archives = ValueNotifier<NavigationActivityStatus>(
        const NavigationArchiveStatus(extracting: 1, waiting: 2, progress: 40),
      );
      addTearDown(archives.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: const Text('page'),
              bottomNavigationBar: AppNavigation(
                selectedIndex: 4,
                archives: archives,
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const Key('navigation-transfer-progress')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('navigation-transfer-count')),
        findsOneWidget,
      );
      expect(find.text('3'), findsOneWidget);

      archives.value = const NavigationArchiveStatus(completion: 1);
      await tester.pump();
      expect(
        find.byKey(const Key('navigation-transfer-complete')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('navigation-transfer-count')), findsNothing);
    },
  );
}
