import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_download_models.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/downloads_page.dart';
import 'package:guomu/hg/pages/settings_page.dart';
import 'package:guomu/hg/services/hg_announcement_service.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeApi extends HgApi {
  _FakeApi() : super(baseUrl: 'https://example.test');
}

class _ManualUpdateApi extends _FakeApi {
  final requests = <Completer<HgVideoDetail>>[];

  @override
  Future<HgVideoDetail> video(int id) {
    final reply = Completer<HgVideoDetail>();
    requests.add(reply);
    return reply.future;
  }
}

Future<_ManualUpdateApi> _openManualChecks(
  WidgetTester tester, {
  bool includeSecond = false,
}) async {
  const tracked = HgDownloadTask(
    videoId: 11,
    title: '追更合成短剧',
    cover: '',
    state: '追更中',
    autoUpdate: false,
    totalEpisodes: 1,
    lastKnownEpisode: 1,
  );
  SharedPreferences.setMockInitialValues({
    'guomu.downloads.v1': jsonEncode([
      tracked.toJson(),
      if (includeSecond)
        {...tracked.toJson(), 'video_id': 12, 'title': '另一部追更合成短剧'},
    ]),
  });
  final prefs = await SharedPreferences.getInstance();
  final api = _ManualUpdateApi();
  final manager = HgDownloadManager(api, prefs);
  addTearDown(manager.dispose);
  await manager.restore();
  await tester.pumpWidget(_host(manager, api));
  await tester.pumpAndSettle();
  return api;
}

class _PreviewDownloads extends HgDownloadManager {
  _PreviewDownloads(this.api, SharedPreferences prefs, this._previewTasks)
    : super(api, prefs);

  final _FakeApi api;
  final List<HgDownloadTask> _previewTasks;
  int resumeCalls = 0;
  Completer<void>? pendingResume;
  final removedIds = <int>[];

  @override
  List<HgDownloadTask> get tasks => _previewTasks;

  @override
  HgDownloadTask? taskFor(int videoId) {
    for (final task in _previewTasks) {
      if (task.videoId == videoId) return task;
    }
    return null;
  }

  @override
  Future<void> restore() async {}

  @override
  Future<void> resumeDownload(int videoId) async {
    resumeCalls++;
    await pendingResume?.future;
  }

  @override
  Future<void> remove(int videoId) async {
    removedIds.add(videoId);
  }
}

class _ClearDownloads extends _PreviewDownloads {
  _ClearDownloads(SharedPreferences prefs, List<HgDownloadTask> tasks)
    : super(_FakeApi(), prefs, tasks);

  final attempts = <Completer<void>>[];

  @override
  Future<void> clear() async {
    final result = Completer<void>();
    attempts.add(result);
    await result.future;
    _previewTasks.clear();
    notifyListeners();
  }
}

class _ColdDownloads extends HgDownloadManager {
  _ColdDownloads(super.api, super.prefs);

  final localIndex = Completer<List<HgDownloadTask>>();
  Future<void>? _restoreFuture;
  List<HgDownloadTask> _restoredTasks = const [];

  @override
  List<HgDownloadTask> get tasks => _restoredTasks;

  @override
  Future<void> restore() => _restoreFuture ??= localIndex.future.then((tasks) {
    _restoredTasks = tasks;
    notifyListeners();
  });
}

Future<_PreviewDownloads> _managerFor(HgDownloadTask task) {
  return _managerForTasks([task]);
}

Future<_PreviewDownloads> _managerForTasks(List<HgDownloadTask> tasks) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  return _PreviewDownloads(_FakeApi(), prefs, tasks);
}

Widget _host(HgDownloadManager manager, HgApi api) {
  return MultiProvider(
    providers: [
      Provider<HgApi>.value(value: api),
      ChangeNotifierProvider<HgDownloadManager>.value(value: manager),
    ],
    child: MaterialApp(
      theme: buildHgTheme(Brightness.light),
      home: const DownloadsPage(),
    ),
  );
}

void main() {
  testWidgets(
    'opening downloads before local restoration shows completed caches, not an empty tab',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final api = _FakeApi();
      final downloads = _ColdDownloads(api, prefs);
      addTearDown(downloads.dispose);
      // Match application startup: local restoration is in progress before the
      // Settings → My Downloads route is opened.
      unawaited(downloads.restore());
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<HgApi>.value(value: api),
            ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
            ChangeNotifierProvider(create: (_) => SourceController(prefs)),
            ChangeNotifierProvider(create: (_) => ThemeController(prefs)),
            ChangeNotifierProvider(
              create: (_) => HgAnnouncementController(prefs),
            ),
            ChangeNotifierProvider<HgDownloadManager>.value(value: downloads),
          ],
          child: MaterialApp(
            theme: buildHgTheme(Brightness.light),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('我的下载').hitTestable());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(DownloadsPage), findsOneWidget);
      expect(
        find.text('没有进行中的下载'),
        findsNothing,
        reason: 'An unfinished index is not an empty download library',
      );
      expect(find.text('正在读取本地下载'), findsOneWidget);

      downloads.localIndex.complete([
        const HgDownloadTask(
          videoId: 333,
          title: '合成已缓存短剧',
          cover: '',
          state: '已缓存',
          totalEpisodes: 1,
          episodes: {
            1: HgDownloadedEpisode(
              number: 1,
              directory: '',
              manifestPath: '',
              bytes: 16,
              updatedAt: '',
            ),
          },
        ),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('正在读取本地下载'), findsNothing);
      expect(find.text('合成已缓存短剧').hitTestable(), findsOneWidget);
      expect(find.text('没有进行中的下载'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final keepFirst in [true, false]) {
    testWidgets(
      'restored cache offers resume with ${keepFirst ? 'one missing file' : 'all files missing'}',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final root = Directory.systemTemp.createTempSync('dramora-restore-ui-');
        addTearDown(() => root.deleteSync(recursive: true));
        final first = File('${root.path}/episode-1.mp4');
        if (keepFirst) first.writeAsBytesSync([0, 1, 2, 3]);
        final task = HgDownloadTask(
          videoId: 51,
          title: '复测离线缓存',
          cover: '',
          totalEpisodes: 2,
          state: '已缓存',
          progress: 1,
          receivedBytes: 8,
          totalBytes: 8,
          episodes: {
            for (final n in [1, 2])
              n: HgDownloadedEpisode(
                number: n,
                directory: root.path,
                manifestPath: '${root.path}/episode-$n.mp4',
                bytes: 4,
                updatedAt: '',
              ),
          },
        );
        SharedPreferences.setMockInitialValues({
          'guomu.downloads.v1': jsonEncode([task.toJson()]),
        });
        final prefs = await SharedPreferences.getInstance();
        final api = _ManualUpdateApi();
        final manager = HgDownloadManager(api, prefs);
        addTearDown(manager.dispose);
        await tester.runAsync(manager.restore);
        await tester.pumpWidget(_host(manager, api));
        await tester.pumpAndSettle();

        expect(
          find.text(keepFirst ? '部分缓存 · 已缓存 1/2 集' : '已暂停 · 可继续下载'),
          findsOneWidget,
        );
        final repaired = manager.tasks.single;
        expect(repaired.episodes.keys, keepFirst ? [1] : isEmpty);
        expect(repaired.progress, keepFirst ? .5 : 0);
        expect(repaired.downloadedBytes, keepFirst ? 4 : 0);
        expect(repaired.isComplete, isFalse);

        final saved = HgDownloadTask.decodeList(
          prefs.getString('guomu.downloads.v1'),
        ).single;
        expect(saved.state, repaired.state);
        expect(saved.episodes.keys, repaired.episodes.keys);
        expect(saved.receivedBytes, repaired.downloadedBytes);

        await tester.tap(find.byKey(const ValueKey('hg-download-resume-51')));
        await tester.pump();
        expect(api.requests, hasLength(1));
        api.requests.single.completeError(const HgApiException('模拟网络离线'));
        await tester.pumpAndSettle();
        expect(find.text('模拟网络离线'), findsOneWidget);
        expect(manager.tasks.single.episodes.keys, repaired.episodes.keys);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('another tap cannot report success while the check is pending', (
    tester,
  ) async {
    final api = await _openManualChecks(tester);
    final check = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '检查追更',
    );
    await tester.tap(check);
    await tester.pump();
    expect(api.requests, hasLength(1));
    // Tap again before the first request returns.
    await tester.tap(check);
    await tester.pump();
    expect(api.requests, hasLength(1));
    expect(find.text('已检查追更'), findsNothing);
    expect(tester.widget<IconButton>(check).onPressed, isNull);

    api.requests.single.complete(
      HgVideoDetail.fromJson({'id': 11, 'title': '追更合成短剧', 'episode_count': 1}),
    );
    await tester.pumpAndSettle();
    expect(find.text('已检查追更'), findsOneWidget);
    expect(tester.widget<IconButton>(check).onPressed, isNotNull);
  });

  testWidgets(
    'a failed drama update check reports failure and stays retryable',
    (tester) async {
      final api = await _openManualChecks(tester);
      final check = find.byTooltip('检查追更');
      await tester.tap(check);
      await tester.pump();
      api.requests.single.completeError(const HgApiException('模拟更新接口离线'));
      await tester.pumpAndSettle();
      expect(find.text('已检查追更'), findsNothing);
      expect(find.text('1 部短剧检查失败，请重试'), findsOneWidget);
      expect(find.text('追更合成短剧'), findsOneWidget);

      await tester.tap(check);
      await tester.pump();
      expect(api.requests, hasLength(2));
      api.requests.last.complete(
        HgVideoDetail.fromJson({
          'id': 11,
          'title': '追更合成短剧',
          'episode_count': 1,
        }),
      );
      await tester.pumpAndSettle();
      expect(find.text('已检查追更'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('manual update check reports partial failure without aborting', (
    tester,
  ) async {
    final api = await _openManualChecks(tester, includeSecond: true);
    await tester.tap(find.byTooltip('检查追更'));
    await tester.pump();
    api.requests.first.completeError(const HgApiException('模拟第一个接口离线'));
    await tester.pump();
    expect(api.requests, hasLength(2));
    api.requests.last.complete(
      HgVideoDetail.fromJson({
        'id': 12,
        'title': '另一部追更合成短剧',
        'episode_count': 1,
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('已检查 1 部，1 部短剧检查失败，请重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'active download shows current bytes, speed and smooth progress',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const mib = 1024 * 1024;
      final manager = await _managerFor(
        const HgDownloadTask(
          videoId: 10586,
          title: '蜜桃臀',
          cover: '',
          state: '下载中 · 第 1/6 集',
          totalEpisodes: 6,
          progress: 0.1,
          receivedBytes: 20 * mib,
          totalBytes: 500 * mib,
          speedBytesPerSecond: 100 * 1024,
        ),
      );
      addTearDown(manager.dispose);
      await tester.pumpWidget(_host(manager, manager.api));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.textContaining('100.0 KB/s'), findsOneWidget);
      expect(find.text('本集 20.0 MB / 500.0 MB'), findsOneWidget);
      expect(find.textContaining('剩余 1 小时'), findsOneWidget);
      final progress = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(progress.value, closeTo(0.1, 0.001));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('paused download shows pending resume and can retry a failure', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final manager = await _managerFor(
      const HgDownloadTask(
        videoId: 11734,
        title: '寄生帚',
        cover: '',
        state: '已暂停',
        totalEpisodes: 6,
        lastError: 'network',
      ),
    );
    addTearDown(manager.dispose);
    final pending = Completer<void>();
    manager.pendingResume = pending;

    await tester.pumpWidget(_host(manager, manager.api));
    await tester.pump();

    try {
      expect(find.text('已暂停 · 可继续下载'), findsOneWidget);
      final resume = find.byKey(const ValueKey('hg-download-resume-11734'));
      expect(find.byTooltip('继续下载'), findsOneWidget);
      await tester.tap(resume);
      await tester.pump();
      expect(manager.resumeCalls, 1);
      expect(find.byTooltip('正在恢复下载'), findsOneWidget);
      expect(find.byTooltip('继续下载'), findsNothing);

      await tester.tap(resume);
      await tester.pump();
      expect(manager.resumeCalls, 1);
      expect(find.byType(DownloadsPage), findsOneWidget);

      pending.completeError(const HgApiException('模拟恢复下载失败'));
      await tester.pumpAndSettle();
      expect(find.text('模拟恢复下载失败'), findsOneWidget);
      expect(find.byTooltip('正在恢复下载'), findsNothing);
      expect(find.byTooltip('继续下载'), findsOneWidget);

      manager.pendingResume = null;
      await tester.tap(resume);
      await tester.pumpAndSettle();
      expect(manager.resumeCalls, 2);
      expect(find.byTooltip('继续下载'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      if (!pending.isCompleted) {
        pending.complete();
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('clearing downloads confirms and can retry a storage failure', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final manager = _ClearDownloads(await SharedPreferences.getInstance(), [
      const HgDownloadTask(
        videoId: 17,
        title: '合成下载甲',
        cover: '',
        state: '已暂停',
        totalEpisodes: 6,
      ),
      const HgDownloadTask(
        videoId: 18,
        title: '合成下载乙',
        cover: '',
        state: '已暂停',
        totalEpisodes: 3,
      ),
    ]);
    addTearDown(manager.dispose);
    await tester.pumpWidget(_host(manager, manager.api));
    await tester.pumpAndSettle();

    final clear = find.widgetWithText(TextButton, '清空');
    final processing = find.widgetWithText(TextButton, '处理中…');
    final confirm = find.byKey(const ValueKey('hg-confirm-sheet-action'));
    final cancel = find.byKey(const ValueKey('hg-confirm-sheet-cancel'));
    final first = find.text('合成下载甲');
    final second = find.text('合成下载乙');
    Future<void> openConfirmation() async {
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(find.text('清除全部缓存？'), findsOneWidget);
    }

    await openConfirmation();
    expect(manager.attempts, isEmpty);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(manager.attempts, isEmpty);
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);

    try {
      await openConfirmation();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(manager.attempts, hasLength(1));
      expect(tester.widget<TextButton>(processing).onPressed, isNull);
      await tester.tapAt(tester.getCenter(processing));
      await tester.pump();
      expect(manager.attempts, hasLength(1));
      expect(confirm, findsNothing);

      manager.attempts.single.completeError(
        FileSystemException(
          '合成离线目录暂不可用',
          'synthetic/${manager.tasks.first.videoId}',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('清空下载失败，请重试'), findsOneWidget);
      expect(first, findsOneWidget);
      expect(second, findsOneWidget);
      expect(tester.widget<TextButton>(clear).onPressed, isNotNull);

      await openConfirmation();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(manager.attempts, hasLength(2));
      manager.attempts.last.complete();
      await tester.pumpAndSettle();
      expect(first, findsNothing);
      expect(second, findsNothing);
      expect(find.text('没有进行中的下载'), findsOneWidget);
      expect(clear, findsNothing);
      expect(processing, findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      for (final pending in manager.attempts.where((p) => !p.isCompleted)) {
        pending.complete();
      }
      await tester.pumpAndSettle();
    }
  });

  testWidgets('downloaded tab asks before deleting a single download', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final manager = await _managerFor(
      const HgDownloadTask(
        videoId: 20001,
        title: '已下载短剧',
        cover: 'https://example.test/cover.jpg',
        localCover: '/documents/guomu/covers/cover-20001.jpg',
        state: '已缓存',
        totalEpisodes: 1,
        episodes: {
          1: HgDownloadedEpisode(
            number: 1,
            directory: '/documents/guomu/downloads/20001/1',
            manifestPath: '/documents/guomu/downloads/20001/1/index.m3u8',
            bytes: 1024,
            updatedAt: '2026-11-26T00:00:00Z',
          ),
        },
      ),
    );
    addTearDown(manager.dispose);
    await tester.pumpWidget(_host(manager, manager.api));
    await tester.pumpAndSettle();

    await tester.tap(find.text('已下载'));
    await tester.pumpAndSettle();
    expect(find.text('已下载短剧'), findsOneWidget);

    final semantics = tester.ensureSemantics();
    try {
      await tester.pump();
      final deleteAction = find.bySemanticsLabel('删除');
      final deleteButton = find.byKey(
        const ValueKey('hg-download-delete-20001'),
      );
      final confirm = find.byKey(const ValueKey('hg-confirm-sheet-action'));
      final cancel = find.byKey(const ValueKey('hg-confirm-sheet-cancel'));
      expect(deleteAction, findsNothing);
      final swipe = find.byKey(const ValueKey('hg-download-swipe-20001'));
      await tester.drag(swipe, const Offset(-100, 0));
      await tester.pumpAndSettle();
      expect(deleteAction, findsOneWidget);
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      expect(find.text('删除这部短剧的下载？'), findsOneWidget);
      expect(find.textContaining('「已下载短剧」'), findsOneWidget);
      expect(manager.removedIds, isEmpty);
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(confirm, findsNothing);
      expect(manager.removedIds, isEmpty);
      expect(find.text('已下载短剧'), findsOneWidget);
      expect(deleteAction, findsNothing);

      Future<void> runAccessibleAction(String label) async {
        final action = find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              (w.properties.customSemanticsActions?.keys.any(
                    (action) => action.label == label,
                  ) ??
                  false),
        );
        final node = tester.getSemantics(action);
        final actionId = CustomSemanticsAction.getIdentifier(
          CustomSemanticsAction(label: label),
        );
        expect(
          node.getSemanticsData().customSemanticsActionIds,
          contains(actionId),
        );
        node.owner!.performAction(
          node.id,
          SemanticsAction.customAction,
          actionId,
        );
        await tester.pumpAndSettle();
      }

      await runAccessibleAction('显示删除按钮');
      expect(deleteAction, findsOneWidget);
      await runAccessibleAction('关闭删除按钮');
      expect(deleteAction, findsNothing);
      expect(
        manager.removedIds,
        isEmpty,
        reason: 'Revealing or hiding is not deleting',
      );
      await runAccessibleAction('显示删除按钮');
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      expect(manager.removedIds, isEmpty);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(manager.removedIds, [20001]);
      expect(deleteAction, findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
