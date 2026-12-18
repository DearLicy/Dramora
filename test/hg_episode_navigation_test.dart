import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/models/hg_download_models.dart';
import 'package:guomu/hg/pages/detail_page.dart';
import 'package:guomu/hg/pages/downloads_page.dart';
import 'package:guomu/hg/pages/episodes_sheet.dart';
import 'package:guomu/hg/pages/short_video_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:guomu/hg/utils/hg_local_history.dart';
import 'package:guomu/hg/widgets/hg_pressable.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

HgVideoDetail _detail({int id = 1, List<int>? numbers}) =>
    HgVideoDetail.fromJson({
      'id': id,
      'title': '仅供回归测试的短剧',
      'cover': '',
      'episode_count': 90,
      'total_episodes': 90,
      'is_finished': true,
      'episodes': [
        for (final n in numbers ?? List.generate(90, (i) => i + 1))
          {'ep_num': n},
      ],
    });

class _EpisodeApi extends HgApi {
  _EpisodeApi() : super(baseUrl: 'https://example.test');
  final requests = <int>[];
  final videoRequests = <int>[];
  final videoDetails = <int, Future<HgVideoDetail>>{};
  @override
  Future<HgVideoDetail> video(int id) async {
    videoRequests.add(id);
    final detail = videoDetails[id];
    return detail == null ? _detail(id: id) : await detail;
  }

  @override
  Future<HgPlayInfo> playback(int videoId, int episode) async {
    requests.add(episode);
    return HgPlayInfo(
      videoId: videoId,
      episode: episode,
      videoUrl: 'https://example.test/$episode.mp4',
    );
  }

  @override
  Future<void> prefetchPlaybackAround(
    HgVideoDetail detail,
    int currentEpisode,
  ) async {}
}

class _Players extends VideoPlayerPlatform {
  final events = <int, StreamController<VideoEvent>>{};
  final episodes = <int, int>{};
  final playing = <int, bool>{};
  final positions = <int, Duration>{};
  Completer<void>? pendingSeek;
  int get active => playing.entries.singleWhere((e) => e.value).key;
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = events.length + 1;
    final stream = events[id] = StreamController<VideoEvent>();
    episodes[id] = int.parse(
      Uri.parse(options.dataSource.uri!).pathSegments.first.split('.').first,
    );
    positions[id] = Duration.zero;
    stream.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 100),
        size: const Size(1080, 1920),
      ),
    );
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => events[playerId]!.stream;
  @override
  Future<void> dispose(int playerId) async {
    playing[playerId] = false;
  }

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> pause(int playerId) async {
    playing[playerId] = false;
  }

  @override
  Future<void> play(int playerId) async {
    playing[playerId] = true;
  }

  @override
  Future<Duration> getPosition(int playerId) async => positions[playerId]!;
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    await pendingSeek?.future;
    positions[playerId] = position;
  }

  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const ColoredBox(color: Colors.black);
}

class _CachedDownloads extends HgDownloadManager {
  _CachedDownloads(super.api, super.prefs, this.task);
  final HgDownloadTask task;
  @override
  bool get localIndexReady => true;
  @override
  List<HgDownloadTask> get tasks => [task];
  @override
  HgDownloadTask? taskFor(int videoId) => videoId == task.videoId ? task : null;
  @override
  Future<void> restore() async {}
}

Future<void> _frames(WidgetTester tester, [int count = 12]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late _EpisodeApi api;
  late _Players platform;
  late VideoPlayerPlatform previous;
  late SharedPreferences prefs;
  late AuthController auth;
  late HgDownloadManager downloads;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    api = _EpisodeApi();
    auth = AuthController(api, prefs);
    downloads = HgDownloadManager(api, prefs);
    previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform = _Players();
  });
  tearDown(() async {
    if (platform.pendingSeek?.isCompleted == false) {
      platform.pendingSeek!.complete();
    }
    for (final stream in platform.events.values) {
      await stream.close();
    }
    VideoPlayerPlatform.instance = previous;
    auth.dispose();
    downloads.dispose();
  });
  Widget host(Widget child, {HgDownloadManager? manager}) => MultiProvider(
    providers: [
      Provider<HgApi>.value(value: api),
      ChangeNotifierProvider.value(value: auth),
      ChangeNotifierProvider<HgDownloadManager>.value(
        value: manager ?? downloads,
      ),
    ],
    child: MaterialApp(theme: buildHgTheme(Brightness.light), home: child),
  );

  for (final size in [const Size(320, 700), const Size(844, 390)]) {
    testWidgets(
      'episode sheet keeps selection reachable and cells tappable at $size',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        int? selected;
        await tester.pumpWidget(
          host(
            Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    selected = await showEpisodesSheet(
                      context,
                      detail: _detail(
                        numbers: List.generate(45, (i) => 101 + i),
                      ),
                      currentEpisode: 135,
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('131-145'), findsOneWidget);
        expect(find.text('135').hitTestable(), findsOneWidget);
        final cell = find
            .ancestor(of: find.text('135'), matching: find.byType(HgInkWell))
            .first;
        final bounds = tester.getSize(cell);
        expect(bounds.width, greaterThanOrEqualTo(44));
        expect(bounds.height, greaterThanOrEqualTo(44));
        await tester.tap(find.text('135'));
        await tester.pumpAndSettle();
        expect(selected, 135);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('episode sheet can switch tabs and jump episodes by keyboard', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      tester.view.physicalSize = const Size(1000, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      int? selected;
      await tester.pumpWidget(
        host(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  selected = await showEpisodesSheet(
                    context,
                    detail: _detail(numbers: List.generate(61, (i) => i + 1)),
                    currentEpisode: 1,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      Future<void> focusByTab(String label) async {
        final target = find.text(label);
        expect(target, findsOneWidget);
        for (var i = 0; i < 10; i++) {
          if (Focus.maybeOf(tester.element(target))?.hasPrimaryFocus ?? false) {
            return;
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
        }
        expect(
          Focus.maybeOf(tester.element(target))?.hasPrimaryFocus == true,
          isTrue,
          reason: 'Tab must reach $label in the episode sheet',
        );
      }

      void expectControl(String label, {required bool selected}) {
        final target = find.bySemanticsLabel(label);
        expect(target, findsOneWidget);
        final data = tester.getSemantics(target).getSemanticsData();
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.flagsCollection.isFocusable, isTrue);
        expect(data.flagsCollection.isSelected, selected);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
      }

      expectControl('选集', selected: true);
      expectControl('第 1 至 30 集', selected: true);
      expectControl('第 1 集', selected: true);
      await focusByTab('简介');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('1-30'), findsNothing);
      expectControl('简介', selected: true);
      await focusByTab('选集');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await focusByTab('61-61');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expectControl('集数范围：仅第 61 集', selected: true);
      expectControl('第 61 集', selected: false);
      // Return to the preceding range without leaving the range controls.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(
        Focus.maybeOf(tester.element(find.text('31-60')))?.hasPrimaryFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expectControl('第 31 至 60 集', selected: true);
      expectControl('第 1 至 30 集', selected: false);
      expectControl('第 31 集', selected: false);
      await focusByTab('31');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, 31);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'selecting a distant episode skips intermediate playback and then auto plays next',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      HgLocalHistory.resetQueueForTesting();
      await tester.pumpWidget(host(const ShortVideoPage(videoIds: [1])));
      await _frames(tester);
      expect(platform.episodes[platform.active], 1);
      await tester.tap(find.textContaining('当前第 1 集').first);
      await _frames(tester);
      await tester.tap(find.text('31-60'));
      await _frames(tester, 3);
      await tester.ensureVisible(find.text('31'));
      await tester.tap(find.text('31'));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await _frames(tester);
      expect(platform.episodes[platform.active], 31);
      expect(api.requests.where((e) => e > 2 && e < 30), isEmpty);
      expect((await HgLocalHistory.find(1))!.lastEpisode, 31);
      platform.events[platform.active]!.add(
        VideoEvent(eventType: VideoEventType.completed),
      );
      await _frames(tester);
      expect(platform.episodes[platform.active], 32);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await _frames(tester, 2);
    },
  );

  testWidgets(
    'autoplay waits for next drama already preloading when the finale ends',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      HgLocalHistory.resetQueueForTesting();
      final nextDetail = Completer<HgVideoDetail>();
      api.videoDetails[1] = Future.value(_detail(numbers: [1]));
      api.videoDetails[2] = nextDetail.future;

      await tester.pumpWidget(host(const ShortVideoPage(videoIds: [1, 2])));
      await _frames(tester);
      expect(api.videoRequests, [1, 2]);
      final finale = platform.active;
      expect(platform.episodes[finale], 1);
      platform.events[finale]!.add(
        VideoEvent(eventType: VideoEventType.completed),
      );
      await _frames(tester, 3);
      expect(api.videoRequests, [1, 2]);
      expect(api.requests, [1]);

      nextDetail.complete(_detail(id: 2, numbers: [2]));
      await _frames(tester, 24);
      expect(
        platform.playing.entries
            .where((e) => e.value)
            .map((e) => platform.episodes[e.key]),
        [2],
      );
      expect(api.videoRequests, [1, 2]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await _frames(tester, 2);
    },
  );

  testWidgets(
    'a delayed next drama does not override a manual episode change',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      HgLocalHistory.resetQueueForTesting();
      final nextDetail = Completer<HgVideoDetail>();
      api.videoDetails[1] = Future.value(_detail(numbers: [1, 2]));
      api.videoDetails[2] = nextDetail.future;

      await tester.pumpWidget(
        host(const ShortVideoPage(videoIds: [1, 2], initialEpisode: 2)),
      );
      await _frames(tester);
      expect(api.videoRequests, [1, 2]);
      final finale = platform.active;
      expect(platform.episodes[finale], 2);
      platform.events[finale]!.add(
        VideoEvent(eventType: VideoEventType.completed),
      );
      await _frames(tester, 2);
      await tester.dragFrom(const Offset(170, 230), const Offset(0, 650));
      await _frames(tester);
      expect(platform.episodes[platform.active], 1);

      nextDetail.complete(_detail(id: 2, numbers: [3]));
      await _frames(tester, 24);
      expect(platform.episodes[platform.active], 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await _frames(tester, 2);
    },
  );

  for (final returnFirst in [false, true]) {
    testWidgets(
      'autoplay pending before opening details cannot play the next drama ${returnFirst ? 'after return' : 'behind details'}',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        HgLocalHistory.resetQueueForTesting();
        final nextDetail = Completer<HgVideoDetail>();
        api.videoDetails[1] = Future.value(_detail(numbers: [1]));
        api.videoDetails[2] = nextDetail.future;
        await tester.pumpWidget(host(const ShortVideoPage(videoIds: [1, 2])));
        await _frames(tester);
        expect(api.videoRequests, [1, 2]);
        final finale = platform.active;
        platform.events[finale]!.add(
          VideoEvent(eventType: VideoEventType.completed),
        );
        await _frames(tester, 2);
        expect(nextDetail.isCompleted, isFalse);
        expect(api.requests, [1]);

        await tester.tap(
          find.byKey(const ValueKey('hg-player-title-detail-1-1')),
        );
        // Exercise both a result during the detail transition and one after
        // the user has fully returned to the original player.
        await _frames(tester, returnFirst ? 12 : 6);
        expect(find.byType(DramaDetailPage), findsOneWidget);
        expect(platform.playing.values, everyElement(isFalse));
        final detailBack = find.descendant(
          of: find.byType(DramaDetailPage),
          matching: find.byIcon(Icons.arrow_back_ios_new_rounded),
        );
        if (returnFirst) {
          await tester.tap(detailBack);
          await _frames(tester);
          expect(find.byType(DramaDetailPage), findsNothing);
        }

        nextDetail.complete(_detail(id: 2, numbers: [2]));
        await _frames(tester, 24);
        expect(
          platform.playing.entries
              .where((p) => p.value)
              .map((p) => platform.episodes[p.key]),
          isNot(contains(2)),
        );
        expect(await HgLocalHistory.find(2), isNull);
        if (!returnFirst) {
          expect(find.byType(DramaDetailPage), findsOneWidget);
          await tester.tap(detailBack);
          await _frames(tester);
        }
        expect(find.byType(DramaDetailPage), findsNothing);
        expect((await HgLocalHistory.find(1))?.lastEpisode, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await _frames(tester, 2);
      },
    );
  }

  testWidgets(
    'a pending horizontal seek never resumes an episode after it has been swiped away',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      HgLocalHistory.resetQueueForTesting();
      await tester.pumpWidget(host(const ShortVideoPage(videoIds: [1])));
      await _frames(tester);
      final first = platform.active;
      platform.pendingSeek = Completer<void>();
      await tester.dragFrom(const Offset(100, 330), const Offset(140, 0));
      await _frames(tester, 2);
      await tester.dragFrom(const Offset(170, 420), const Offset(0, -650));
      await _frames(tester);
      expect(platform.episodes[platform.active], 2);
      platform.pendingSeek!.complete();
      await _frames(tester, 2);
      expect(platform.playing[first], isFalse);
      expect(platform.episodes[platform.active], 2);
      expect((await HgLocalHistory.find(1))!.lastEpisode, 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await _frames(tester, 2);
    },
  );

  testWidgets(
    'late progress from a departed episode cannot overwrite the new episode history',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      HgLocalHistory.resetQueueForTesting();
      await tester.pumpWidget(host(const ShortVideoPage(videoIds: [1])));
      await _frames(tester);
      platform.positions[platform.active] = const Duration(seconds: 42);
      await _frames(tester, 8);
      await tester.dragFrom(const Offset(170, 420), const Offset(0, -650));
      await _frames(tester);
      final history = (await HgLocalHistory.find(1))!;
      expect(history.lastEpisode, 2);
      expect(history.positionMs, 0);
      await tester.dragFrom(const Offset(170, 230), const Offset(0, 650));
      await _frames(tester);
      expect(platform.episodes[platform.active], 1);
      expect(platform.positions[platform.active], const Duration(seconds: 42));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await _frames(tester, 2);
    },
  );

  for (final state in ['下载中', '已缓存']) {
    testWidgets('detail exposes $state and opens the existing download task', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      HgLocalHistory.resetQueueForTesting();
      final manager = _CachedDownloads(
        api,
        prefs,
        HgDownloadTask(
          videoId: 1,
          title: '缓存回归测试',
          cover: '',
          state: state,
          totalEpisodes: 1,
          episodes: state == '已缓存'
              ? const {
                  1: HgDownloadedEpisode(
                    number: 1,
                    directory: '',
                    manifestPath: '',
                    bytes: 100,
                    updatedAt: '',
                  ),
                }
              : const {},
        ),
      );
      await tester.pumpWidget(
        host(const DramaDetailPage(videoId: 1), manager: manager),
      );
      await _frames(tester);
      final action = find.text(state == '下载中' ? '正在缓存' : '已缓存');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await _frames(tester);
      expect(find.byType(DownloadsPage), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await _frames(tester, 2);
      manager.dispose();
    });
  }

  testWidgets(
    'download page continues the locally recorded episode and position',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      HgLocalHistory.resetQueueForTesting();
      await HgLocalHistory.save(
        videoId: 1,
        title: '缓存回归测试',
        cover: '',
        episode: 5,
        totalEpisodes: 90,
        positionMs: 42000,
        durationMs: 100000,
      );
      final manager = _CachedDownloads(
        api,
        prefs,
        const HgDownloadTask(
          videoId: 1,
          title: '缓存回归测试',
          cover: '',
          totalEpisodes: 90,
          episodes: {
            8: HgDownloadedEpisode(
              number: 8,
              directory: '',
              manifestPath: '',
              bytes: 100,
              updatedAt: '',
            ),
          },
        ),
      );
      await tester.pumpWidget(host(const DownloadsPage(), manager: manager));
      await tester.tap(find.text('缓存回归测试'));
      await _frames(tester);
      final detailPage = tester.widget<DramaDetailPage>(
        find.byType(DramaDetailPage),
      );
      expect(detailPage.videoId, 1);
      expect(detailPage.downloadTask?.videoId, 1);
      await tester.tap(find.byKey(const ValueKey('hg-detail-play')));
      await _frames(tester);
      final page = tester.widget<ShortVideoPage>(find.byType(ShortVideoPage));
      expect(page.initialEpisode, isNull);
      expect(platform.episodes[platform.active], 5);
      expect(platform.positions[platform.active], const Duration(seconds: 42));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await _frames(tester, 2);
      manager.dispose();
    },
  );
}
