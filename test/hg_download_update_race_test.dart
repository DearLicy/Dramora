import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/models/hg_download_models.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _task = HgDownloadTask(
  videoId: 81,
  title: '追更回归测试',
  cover: '',
  state: '追更中',
  totalEpisodes: 1,
  lastKnownEpisode: 1,
  autoUpdate: false,
);

class _UpdateApi extends HgApi {
  _UpdateApi() : super(baseUrl: 'https://example.test');

  final started = Completer<void>();
  final reply = Completer<void>();
  int requests = 0;

  @override
  Future<HgVideoDetail> video(int id) async {
    requests++;
    if (!started.isCompleted) started.complete();
    await reply.future;
    return HgVideoDetail.fromJson({
      'id': id,
      'title': '追更后的标题',
      'episode_count': 2,
    });
  }
}

Future<({HgDownloadManager manager, _UpdateApi api, SharedPreferences prefs})>
_setup() async {
  final root = await Directory('.tmp').create(recursive: true);
  final docs = await root.createTemp('download-update-race-');
  addTearDown(() => docs.delete(recursive: true));
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (_) async => docs.path);
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  SharedPreferences.setMockInitialValues({
    'guomu.downloads.v1': jsonEncode([_task.toJson()]),
  });
  final prefs = await SharedPreferences.getInstance();
  final api = _UpdateApi();
  final manager = HgDownloadManager(api, prefs);
  addTearDown(manager.dispose);
  return (manager: manager, api: api, prefs: prefs);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final action in ['remove', 'clear', 'replace', 'disable tracking']) {
    test(
      'a late update cannot undo $action or send a stale notification',
      () async {
        final (manager: manager, api: api, prefs: prefs) = await _setup();
        final notifications = <int>[];
        manager.onUpdateFound = (_, count) async => notifications.add(count);
        final check = manager.checkForUpdates();
        await api.started.future;
        if (action == 'clear') {
          await manager.clear();
        } else if (action == 'disable tracking') {
          await manager.toggleTracking(_task.videoId, false);
        } else {
          await manager.remove(_task.videoId);
          if (action == 'replace') {
            await manager.startDramaDownload(
              HgVideoDetail.fromJson({
                'id': _task.videoId,
                'title': '新建的同一剧集任务',
                'episode_count': 1,
              }),
              autoUpdate: false,
              downloadNow: false,
            );
          }
        }
        api.reply.complete();
        await check;

        final persisted = HgDownloadTask.decodeList(
          prefs.getString('guomu.downloads.v1'),
        );
        expect(notifications, isEmpty);
        if (action == 'replace') {
          expect(manager.tasks.single.title, '新建的同一剧集任务');
          expect(persisted.single.lastKnownEpisode, 1);
        } else if (action == 'disable tracking') {
          expect(manager.tasks.single.tracking, isFalse);
          expect(persisted.single.lastKnownEpisode, 1);
        } else {
          expect(manager.tasks, isEmpty);
          expect(persisted, isEmpty);
        }
      },
    );
  }

  test('no update can start while cache files are being cleared', () async {
    final data = await _setup();
    final removingFiles = Completer<void>();
    final allowDelete = Completer<void>();
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final docs = await Directory('.tmp').createTemp('download-clear-pending-');
    addTearDown(() => docs.delete(recursive: true));
    messenger.setMockMethodCallHandler(channel, (_) async {
      if (!removingFiles.isCompleted) removingFiles.complete();
      await allowDelete.future;
      return docs.path;
    });

    final clear = data.manager.clear();
    await removingFiles.future;
    data.api.reply.complete();
    await data.manager.checkForUpdates();
    allowDelete.complete();
    await clear;

    expect(data.api.requests, 0);
    expect(data.manager.tasks, isEmpty);
  });

  test(
    'two overlapping checks find a new episode and notify only once',
    () async {
      final data = await _setup();
      final notifications = <int>[];
      data.manager.onUpdateFound = (_, count) async => notifications.add(count);
      final one = data.manager.checkForUpdates();
      await data.api.started.future;
      final two = data.manager.checkForUpdates();
      await Future<void>.delayed(Duration.zero);
      data.api.reply.complete();
      await Future.wait([one, two]);

      expect(data.api.requests, 1);
      expect(notifications, [1]);
      expect(data.manager.tasks.single.lastKnownEpisode, 2);
      expect(data.manager.tasks.single.state, '有新剧集');
    },
  );
}
