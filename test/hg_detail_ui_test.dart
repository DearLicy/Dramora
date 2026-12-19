import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/models/hg_download_models.dart';
import 'package:guomu/hg/pages/detail_page.dart';
import 'package:guomu/hg/pages/downloads_page.dart';
import 'package:guomu/hg/pages/short_video_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:guomu/hg/utils/hg_local_history.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Exercises a rejected write through the public preferences platform API.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _WatchHistoryStore extends InMemorySharedPreferencesStore {
  _WatchHistoryStore() : super.withData({});

  bool rejectHistoryWrites = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (rejectHistoryWrites && key == 'flutter.guomu.local.history.v1') {
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}

class _DetailApi extends HgApi {
  _DetailApi() : super(baseUrl: 'https://example.test');

  @override
  Future<HgVideoDetail> video(int id) async => HgVideoDetail.fromJson({
    'id': id,
    'title': '界面回归短剧',
    'cover': '',
    'total_episodes': 1,
    'episodes': [
      {'ep_num': 1},
    ],
  });
}

class _OfflineDetailApi extends HgApi {
  _OfflineDetailApi() : super(baseUrl: 'https://example.test');

  @override
  Future<HgVideoDetail> video(int id) async {
    throw Exception('offline');
  }
}

class _SlowDetailApi extends _DetailApi {
  final pending = Completer<HgVideoDetail>();
  final reads = <int>[];
  int playbackRequests = 0;

  @override
  Future<HgVideoDetail> video(int id) {
    reads.add(id);
    return pending.future;
  }

  @override
  Future<HgPlayInfo> playback(int videoId, int episode) async {
    playbackRequests++;
    throw const HgApiException('模拟没有网络');
  }
}

class _CachedEpisodeRequests extends HgDownloadManager {
  _CachedEpisodeRequests(super.api, super.prefs, this.task);

  final HgDownloadTask task;
  final requested = <(int, int)>[];
  final pending = Completer<String?>();

  @override
  List<HgDownloadTask> get tasks => [task];

  @override
  Future<String?> localPlaylist(int videoId, int episode) {
    requested.add((videoId, episode));
    // Test routing to the cached episode, not platform media decoding.
    return pending.future;
  }
}

void main() {
  testWidgets(
    'downloads can resume a cached episode while metadata is pending',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      HgLocalHistory.resetQueueForTesting();
      final api = _SlowDetailApi();
      const task = HgDownloadTask(
        videoId: 19,
        title: '慢网中可续看的离线短剧',
        cover: '',
        state: '部分缓存',
        totalEpisodes: 6,
        episodes: {
          4: HgDownloadedEpisode(
            number: 4,
            directory: 'synthetic',
            manifestPath: 'synthetic/index.m3u8',
            bytes: 10,
            updatedAt: '',
          ),
        },
      );
      await HgLocalHistory.save(
        videoId: task.videoId,
        title: task.title,
        cover: '',
        episode: 4,
        totalEpisodes: 6,
        positionMs: 13000,
      );
      final downloads = _CachedEpisodeRequests(api, prefs, task);
      addTearDown(downloads.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<HgApi>.value(value: api),
            ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
            ChangeNotifierProvider<HgDownloadManager>.value(value: downloads),
          ],
          child: MaterialApp(
            theme: buildHgTheme(Brightness.light),
            home: const DownloadsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(task.title).last);
      await tester.pumpAndSettle();
      expect(find.byType(DramaDetailPage), findsOneWidget);
      expect(api.reads, [task.videoId]);
      expect(api.pending.isCompleted, isFalse);
      final play = find.byKey(const ValueKey('hg-detail-play'));
      expect(tester.widget<FilledButton>(play).onPressed, isNotNull);
      expect(find.text('继续观看 · 第 4 集'), findsOneWidget);

      await tester.tap(play);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 360));
      expect(find.byType(ShortVideoPage), findsOneWidget);
      expect(downloads.requested, [(task.videoId, 4)]);
      expect(api.reads, [task.videoId]);
      expect(api.pending.isCompleted, isFalse);
      expect(api.playbackRequests, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('detail action dock fits a narrow phone without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _DetailApi();
    final auth = AuthController(api, prefs);
    final downloads = HgDownloadManager(api, prefs);
    HgLocalHistory.resetQueueForTesting();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<HgApi>.value(value: api),
          ChangeNotifierProvider.value(value: auth),
          ChangeNotifierProvider<HgDownloadManager>.value(value: downloads),
        ],
        child: MaterialApp(
          theme: buildHgTheme(Brightness.light),
          home: const DramaDetailPage(videoId: 1),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));

    expect(find.byKey(const ValueKey('hg-detail-action-dock')), findsOneWidget);
    expect(find.byKey(const ValueKey('hg-detail-follow')), findsOneWidget);
    expect(find.byKey(const ValueKey('hg-detail-play')), findsOneWidget);
    expect(find.text('立即播放 · 第 1 集'), findsOneWidget);
    expect(find.bySemanticsLabel('返回'), findsOneWidget);
    final more = find.bySemanticsLabel('更多操作');
    expect(more, findsOneWidget);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('分享短剧'), findsOneWidget);
    expect(find.text('刷新详情'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('manual drama refresh keeps playback and fetches new episodes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    HgLocalHistory.resetQueueForTesting();

    const path = '/api/videos/19';
    final requests = <(String, String, String)>[];
    const request = ('GET', 'example.test', path);
    final failure = Completer<void>();
    var reject = false;
    var episodes = 1;
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            final read = (options.method, options.uri.host, options.uri.path);
            requests.add(read);
            final unavailable = reject;
            if (unavailable) await failure.future;
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: read != request
                    ? 404
                    : unavailable
                    ? 503
                    : 200,
                data: {
                  'status': 1,
                  'data': {
                    'id': 19,
                    'title': '合成连载短剧',
                    'cover': '',
                    'total_episodes': episodes,
                    'episodes': [
                      for (var n = 1; n <= episodes; n++) {'ep_num': n},
                    ],
                  },
                },
              ),
            );
          },
        ),
      );
    addTearDown(() => dio.close(force: true));
    final api = HgApi(baseUrl: 'https://example.test', dio: dio);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<HgApi>.value(value: api),
          ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
          ChangeNotifierProvider<HgDownloadManager>(
            create: (_) => HgDownloadManager(api, prefs),
          ),
        ],
        child: MaterialApp(
          theme: buildHgTheme(Brightness.light),
          home: const DramaDetailPage(videoId: 19),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, [request]);
    expect(find.text('共 1 集'), findsOneWidget);

    reject = true;
    final play = find.byKey(const ValueKey('hg-detail-play'));
    await tester.tap(find.bySemanticsLabel('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刷新详情'));
    await tester.pumpAndSettle();
    final playableWhileLoading =
        tester.widget<FilledButton>(play).onPressed != null;
    failure.complete();
    await tester.pumpAndSettle();

    expect(requests, List.filled(2, request));
    expect(playableWhileLoading, isTrue);
    expect(tester.widget<FilledButton>(play).onPressed, isNotNull);
    expect(find.text('共 1 集'), findsOneWidget);
    expect((await api.video(19)).episodes.single.number, 1);
    expect(requests, List.filled(2, request));

    reject = false;
    episodes = 2;
    final retry = find.text('刷新详情失败，重试');
    await tester.tap(retry.hitTestable());
    await tester.pumpAndSettle();
    expect(requests, List.filled(3, request));
    expect(retry, findsNothing);
    expect(find.text('共 2 集'), findsOneWidget);

    episodes = 3;
    final scroll = find.byType(CustomScrollView);
    await tester.dragFrom(
      tester.getTopLeft(scroll) + const Offset(190, 100),
      const Offset(0, 460),
    );
    await tester.pumpAndSettle();
    expect(find.text('共 3 集'), findsOneWidget);
    expect((await api.video(19)).episodes.last.number, 3);
    expect(requests, List.filled(4, request));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a rejected watch history deletion keeps resume and can retry', (
    tester,
  ) async {
    final previous = SharedPreferencesStorePlatform.instance;
    final store = _WatchHistoryStore();
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() {
      SharedPreferencesStorePlatform.instance = previous;
      SharedPreferences.resetStatic();
    });
    final prefs = await SharedPreferences.getInstance();
    HgLocalHistory.resetQueueForTesting();
    for (final id in [1, 2]) {
      await HgLocalHistory.save(
        videoId: id,
        title: '合成观看记录 $id',
        cover: '',
        episode: 1,
        totalEpisodes: 1,
        positionMs: 37000,
      );
    }
    final api = _DetailApi();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<HgApi>.value(value: api),
          ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
          ChangeNotifierProvider<HgDownloadManager>(
            create: (_) => HgDownloadManager(api, prefs),
          ),
        ],
        child: MaterialApp(
          theme: buildHgTheme(Brightness.light),
          home: const DramaDetailPage(videoId: 1),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> clearThisDrama() async {
      await tester.tap(find.bySemanticsLabel('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除本剧观看记录'));
      await tester.pumpAndSettle();
    }

    final resume = find.text('继续观看 · 第 1 集');
    expect(resume, findsOneWidget);
    store.rejectHistoryWrites = true;
    await clearThisDrama();
    expect(find.text('本剧观看记录未能清除，请重试'), findsOneWidget);
    expect(find.text('本剧观看记录已清除'), findsNothing);
    expect(resume, findsOneWidget);
    expect((await HgLocalHistory.find(1))?.positionMs, 37000);

    store.rejectHistoryWrites = false;
    await clearThisDrama();
    expect(find.text('本剧观看记录已清除'), findsOneWidget);
    expect(find.text('立即播放 · 第 1 集'), findsOneWidget);
    expect(resume, findsNothing);
    await prefs.reload();
    expect(await HgLocalHistory.find(1), isNull);
    expect((await HgLocalHistory.find(2))?.positionMs, 37000);
    expect(tester.takeException(), isNull);
  });

  for (final savedEpisode in [4, 3]) {
    testWidgets(
      'offline detail uses playable episodes with history at episode $savedEpisode',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        HgLocalHistory.resetQueueForTesting();
        await HgLocalHistory.save(
          videoId: 19,
          title: '部分缓存短剧',
          cover: '',
          episode: savedEpisode,
          totalEpisodes: 6,
          positionMs: 12000,
        );
        final api = _OfflineDetailApi();
        const task = HgDownloadTask(
          videoId: 19,
          title: '部分缓存短剧',
          cover: '',
          totalEpisodes: 6,
          state: '已缓存',
          episodes: {
            2: HgDownloadedEpisode(
              number: 2,
              directory: '',
              manifestPath: '',
              bytes: 1,
              updatedAt: '',
            ),
            4: HgDownloadedEpisode(
              number: 4,
              directory: '',
              manifestPath: '',
              bytes: 1,
              updatedAt: '',
            ),
          },
        );
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider<HgApi>.value(value: api),
              ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
              ChangeNotifierProvider(
                create: (_) => HgDownloadManager(api, prefs),
              ),
            ],
            child: MaterialApp(
              theme: buildHgTheme(Brightness.dark),
              home: const DramaDetailPage(videoId: 19, downloadTask: task),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(savedEpisode == 4 ? '继续观看 · 第 4 集' : '立即播放 · 第 2 集'),
          findsOneWidget,
        );
        final play = tester.widget<FilledButton>(
          find.byKey(const ValueKey('hg-detail-play')),
        );
        expect(play.onPressed, isNotNull);

        await tester.tap(find.bySemanticsLabel('更多操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('清除本剧观看记录'));
        await tester.pumpAndSettle();
        expect(await HgLocalHistory.find(19), isNull);
        expect(find.text('立即播放 · 第 2 集'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('cached drama detail and play action remain available offline', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _OfflineDetailApi();
    final auth = AuthController(api, prefs);
    final downloads = HgDownloadManager(api, prefs);
    HgLocalHistory.resetQueueForTesting();
    const task = HgDownloadTask(
      videoId: 9,
      title: '离线缓存短剧',
      cover: '',
      totalEpisodes: 2,
      state: '已缓存',
      episodes: {
        1: HgDownloadedEpisode(
          number: 1,
          directory: '',
          manifestPath: '',
          bytes: 1,
          updatedAt: '',
        ),
        2: HgDownloadedEpisode(
          number: 2,
          directory: '',
          manifestPath: '',
          bytes: 1,
          updatedAt: '',
        ),
      },
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<HgApi>.value(value: api),
          ChangeNotifierProvider.value(value: auth),
          ChangeNotifierProvider<HgDownloadManager>.value(value: downloads),
        ],
        child: MaterialApp(
          theme: buildHgTheme(Brightness.dark),
          home: const DramaDetailPage(videoId: 9, downloadTask: task),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('离线缓存短剧'), findsWidgets);
    final play = tester.widget<FilledButton>(
      find.byKey(const ValueKey('hg-detail-play')),
    );
    expect(play.onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
