import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/detail_page.dart';
import 'package:guomu/hg/pages/short_video_page.dart';
import 'package:guomu/hg/services/hg_wake_lock_service.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:guomu/hg/utils/hg_local_history.dart';
import 'package:guomu/hg/utils/hg_player_display_native.dart';
import 'package:guomu/hg/widgets/hg_article_video.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _VideoPlatform extends VideoPlayerPlatform {
  final events = <int, StreamController<VideoEvent>>{};
  final playing = <int, bool>{};
  final sources = <int, String>{};
  final volumes = <int, double>{};
  final starts = <({int id, double volume})>[];
  final positions = <int, Duration>{};
  final seeks = <Duration>[];
  final speeds = <double>[];
  bool failSeek = false;
  Completer<void>? seekPending;

  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = events.length + 1;
    events[id] = StreamController<VideoEvent>()
      ..add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(seconds: 120),
          size: const Size(1920, 1080),
        ),
      );
    playing[id] = false;
    sources[id] = options.dataSource.uri ?? '';
    volumes[id] = 1;
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => events[playerId]!.stream;
  @override
  Future<void> dispose(int playerId) async => playing[playerId] = false;
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {
    volumes[playerId] = volume;
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {
    speeds.add(speed);
  }

  @override
  Future<void> play(int playerId) async {
    starts.add((id: playerId, volume: volumes[playerId] ?? 1));
    playing[playerId] = true;
  }

  @override
  Future<void> pause(int playerId) async => playing[playerId] = false;
  @override
  Future<Duration> getPosition(int playerId) async =>
      positions[playerId] ?? Duration.zero;
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    seeks.add(position);
    await seekPending?.future;
    if (failSeek) throw PlatformException(code: 'seek_failed');
    positions[playerId] = position;
  }

  @override
  Widget buildView(int playerId) => const ColoredBox(color: Color(0xff252525));
}

class _PlayerApi extends HgApi {
  _PlayerApi() : super(baseUrl: 'https://example.test');
  @override
  Future<HgVideoDetail> video(int id) async => HgVideoDetail.fromJson({
    'id': id,
    'title': '播放器交互测试',
    'cover': '',
    'total_episodes': 3,
    'episodes': [
      for (var i = 1; i <= 3; i++) {'ep_num': i},
    ],
  });
  @override
  Future<HgPlayInfo> playback(int videoId, int episode) async => HgPlayInfo(
    videoId: videoId,
    episode: episode,
    videoUrl: 'https://example.test/$episode.m3u8',
  );
  @override
  Future<void> prefetchPlaybackAround(
    HgVideoDetail detail,
    int currentEpisode,
  ) async {}
  @override
  Future<HgCommentPage> comments(
    int videoId,
    int episode, {
    int page = 1,
    int size = 20,
  }) async => const HgCommentPage(items: [], pagination: HgPagination());
}

class _Downloads extends HgDownloadManager {
  _Downloads(super.api, super.prefs);
  @override
  Future<String?> localPlaylist(int videoId, int episode) async => null;
}

void main() {
  late _VideoPlatform platform;
  late VideoPlayerPlatform previous;
  final systemCalls = <MethodCall>[];
  final wakeLockCalls = <bool>[];

  setUp(() async {
    previous = VideoPlayerPlatform.instance;
    platform = _VideoPlatform();
    VideoPlayerPlatform.instance = platform;
    systemCalls.clear();
    wakeLockCalls.clear();
    await HgWakeLockService.resetForTesting();
    HgWakeLockService.toggleForTesting = ({required bool enable}) async {
      wakeLockCalls.add(enable);
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          systemCalls.add(call);
          return null;
        });
  });
  tearDown(() async {
    for (final stream in platform.events.values) {
      await stream.close();
    }
    VideoPlayerPlatform.instance = previous;
    await HgWakeLockService.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  for (final exit in ['返回文章', '退出全屏', '系统返回', '旋转回竖屏', '转屏前退出']) {
    testWidgets(
      'article fullscreen restores portrait and keeps playback via $exit',
      (tester) async {
        HgPlayerDisplay.resetQueueForTesting();
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        late MockStreamHandlerEventSink rotations;
        var cancelled = false;
        tester.binding.defaultBinaryMessenger.setMockStreamHandler(
          const EventChannel('com.guomu.huangguo/article_orientation'),
          MockStreamHandler.inline(
            onListen: (_, sink) {
              rotations = sink;
            },
            onCancel: (_) {
              cancelled = true;
            },
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                children: const [
                  Text('文章正文'),
                  HgArticleVideo(url: 'https://example.test/a.mp4'),
                  HgArticleVideo(url: 'https://example.test/b.mp4'),
                  HgArticleVideo(url: ''),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('视频暂不可用'), findsOneWidget);
        expect(find.byTooltip('全屏播放'), findsNWidgets(2));
        Iterable<MethodCall> orientations() => systemCalls.where(
          (call) => call.method == 'SystemChrome.setPreferredOrientations',
        );
        expect(orientations(), isEmpty);
        await tester.tap(find.byTooltip('播放').first);
        await tester.pump();
        await tester.tap(find.byTooltip('全屏播放').first);
        await tester.pumpAndSettle();
        rotations.success('portrait');
        await tester.pump();
        expect(find.byTooltip('退出全屏'), findsOneWidget);
        expect(
          orientations().single.arguments,
          contains('DeviceOrientation.landscapeLeft'),
        );
        if (exit != '转屏前退出') {
          tester.view.physicalSize = const Size(844, 390);
          await tester.pumpAndSettle();
          rotations.success('landscape');
          await tester.pump();
        }
        expect(find.byTooltip('暂停'), findsOneWidget);
        await tester.tap(find.text('1.0x'));
        await tester.pump();
        expect(find.text('1.25x'), findsOneWidget);
        await tester.tap(find.byType(Slider));
        await tester.pumpAndSettle();
        expect(platform.seeks.last.inSeconds, closeTo(60, 1));
        if (exit == '系统返回') {
          await tester.binding.handlePopRoute();
        } else if (exit == '旋转回竖屏') {
          rotations.success('portrait');
        } else {
          await tester.tap(find.byTooltip(exit == '转屏前退出' ? '退出全屏' : exit));
        }
        await tester.pumpAndSettle();
        expect(orientations().last.arguments, ['DeviceOrientation.portraitUp']);
        expect(
          systemCalls
              .where((c) => c.method == 'SystemChrome.setEnabledSystemUIMode')
              .last
              .arguments,
          'SystemUiMode.edgeToEdge',
        );
        expect(cancelled, isTrue);
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpAndSettle();
        expect(find.text('文章正文'), findsOneWidget);
        expect(find.text('1.25x'), findsOneWidget);
        expect(platform.events.length, 2);
        expect(platform.playing[1], isTrue);
        expect(platform.positions[1]?.inSeconds, closeTo(60, 1));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      },
    );
  }

  Future<void> mount(
    WidgetTester tester, {
    bool landscape = false,
    bool accessible = false,
  }) async {
    tester.view.physicalSize = landscape
        ? const Size(844, 390)
        : const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _PlayerApi();
    HgLocalHistory.resetQueueForTesting();
    HgPlayerDisplay.resetQueueForTesting();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<HgApi>.value(value: api),
          ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
          ChangeNotifierProvider<HgDownloadManager>(
            create: (_) => _Downloads(api, prefs),
          ),
        ],
        child: MaterialApp(
          theme: buildHgTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(accessibleNavigation: accessible),
            child: child!,
          ),
          home: const ShortVideoPage(videoIds: [1]),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(platform.playing[1], isTrue);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  Future<void> tapSurface(WidgetTester tester) =>
      tester.tapAt(const Offset(290, 150));
  Finder getSurface() => find.byKey(const ValueKey('hg-player-surface')).first;

  testWidgets('clear screen tap restores controls without pausing', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.bySemanticsLabel('清屏观看'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(platform.playing[1], isTrue);
    await tapSurface(tester);
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.bySemanticsLabel('清屏观看'), findsOneWidget);
    expect(platform.playing[1], isTrue);
    await tapSurface(tester);
    await tester.pump(const Duration(milliseconds: 350));
    expect(platform.playing[1], isFalse);
    await tester.tap(find.byKey(const ValueKey('hg-playback-play-button')));
    await tester.pump();
    expect(platform.playing[1], isTrue);
  });

  testWidgets('paused feed resumes with the keyboard play control', (
    tester,
  ) async {
    await mount(tester, accessible: true);
    await tapSurface(tester);
    await tester.pump(const Duration(milliseconds: 350));
    expect(platform.playing[1], isFalse);

    final resume = find.byKey(const ValueKey('hg-playback-play-button'));
    expect(resume.hitTestable(), findsOneWidget);
    final icon = find.descendant(
      of: resume,
      matching: find.byIcon(Icons.play_arrow_rounded),
    );
    bool hasFocus() =>
        Focus.maybeOf(tester.element(icon))?.hasPrimaryFocus == true;
    for (var i = 0; i < 20 && !hasFocus(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(hasFocus(), isTrue, reason: 'Tab must reach the resume control');

    int playCount() => platform.starts.where((event) => event.id == 1).length;
    final starts = playCount();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(platform.playing[1], isTrue);
    expect(playCount(), starts + 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'playback recovery resumes the last position after a stream error',
    (tester) async {
      await mount(tester);
      List<int> episodePlayers() => platform.sources.entries
          .where((entry) => entry.value.endsWith('/1.m3u8'))
          .map((entry) => entry.key)
          .toList();

      Future<void> doubleTapRight() async {
        const right = Offset(320, 300);
        await tester.tapAt(right);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(right);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      Future<void> streamError(int player) async {
        platform.events[player]!.addError(
          PlatformException(
            code: 'VideoError',
            message: 'synthetic media error',
          ),
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      final original = episodePlayers().single;
      await doubleTapRight();
      expect(platform.positions[original], const Duration(seconds: 10));

      await streamError(original);
      expect(episodePlayers(), hasLength(2));
      final automatic = episodePlayers().last;
      expect(platform.playing[automatic], isTrue);
      expect(platform.positions[automatic], const Duration(seconds: 10));

      await doubleTapRight();
      expect(platform.positions[automatic], const Duration(seconds: 20));
      await streamError(automatic);
      expect(episodePlayers(), hasLength(2));

      final retry = find.text('重新加载');
      expect(retry.hitTestable(), findsOneWidget);
      await tester.tap(retry);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(episodePlayers(), hasLength(3));
      final manual = episodePlayers().last;
      expect(platform.playing[manual], isTrue);
      expect(platform.positions[manual], const Duration(seconds: 20));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('automatic stream recovery keeps a paused episode paused', (
    tester,
  ) async {
    await mount(tester, accessible: true);
    List<int> episodePlayers() => platform.sources.entries
        .where((entry) => entry.value.endsWith('/1.m3u8'))
        .map((entry) => entry.key)
        .toList();
    final original = episodePlayers().single;

    const right = Offset(320, 300);
    await tester.tapAt(right);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(right);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    const saved = Duration(seconds: 10);
    expect(platform.positions[original], saved);

    await tapSurface(tester);
    await tester.pump(const Duration(milliseconds: 350));
    expect(platform.playing[original], isFalse);
    platform.events[original]!.addError(
      PlatformException(code: 'VideoError', message: 'synthetic media error'),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(episodePlayers(), hasLength(2));
    final recovered = episodePlayers().last;
    expect(platform.positions[recovered], saved);
    expect(platform.playing[recovered], isFalse);
    expect(platform.starts.where((event) => event.id == recovered), isEmpty);

    final play = find.byKey(const ValueKey('hg-playback-play-button'));
    expect(play.hitTestable(), findsOneWidget);
    await tester.tap(play);
    await tester.pump();
    expect(platform.playing[recovered], isTrue);
    expect(platform.positions[recovered], saved);
    expect(
      platform.starts.where((event) => event.id == recovered),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('double tap right seeks forward ten seconds', (tester) async {
    await mount(tester);
    final right = Offset(320, 300);
    await tester.tapAt(right);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(right);
    await tester.pump();
    await tester.pump();
    expect(platform.seeks, isNotEmpty);
    expect(platform.seeks.last, const Duration(seconds: 10));
    expect(find.text('+10 秒'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('speed sheet selects a playback speed', (tester) async {
    await mount(tester);
    await tester.tap(find.byKey(const ValueKey('hg-speed-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('播放速度'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hg-speed-0.75x')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('0.75x'), findsOneWidget);
    expect(platform.speeds, contains(0.75));
  });

  testWidgets(
    'player title sits above a full-width episode bar and opens detail',
    (tester) async {
      await mount(tester);
      final title = find.byKey(const ValueKey('hg-player-title-detail-1-1'));
      final episodeBar = find.byKey(const ValueKey('hg-watch-all-bar-1-1'));
      expect(title, findsOneWidget);
      expect(episodeBar, findsOneWidget);
      final titleRect = tester.getRect(title);
      final barRect = tester.getRect(episodeBar);
      expect(barRect.width, closeTo(390, 1));
      expect(barRect.bottom, closeTo(844, 1));
      expect(barRect.top - titleRect.bottom, lessThan(60));

      await tester.tap(title);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(DramaDetailPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final playingBefore in [true, false]) {
    testWidgets(
      'opening detail pauses the original player and restores only the previous intent ($playingBefore)',
      (tester) async {
        await mount(tester, accessible: true);
        final title = find.byKey(const ValueKey('hg-player-title-detail-1-1'));
        if (!playingBefore) {
          await tapSurface(tester);
          await tester.pump(const Duration(milliseconds: 300));
        }
        expect(platform.playing[1], playingBefore);
        final starts = platform.starts.where((event) => event.id == 1).length;
        platform.positions[1] = const Duration(seconds: 21);

        await tester.tap(title);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(DramaDetailPage), findsOneWidget);
        expect(platform.playing[1], isFalse);
        expect(
          platform.starts.where((event) => event.id == 1),
          hasLength(starts),
        );

        if (playingBefore) {
          await tester.tap(find.byKey(const ValueKey('hg-detail-play')));
          for (var i = 0; i < 18; i++) {
            await tester.pump(const Duration(milliseconds: 80));
          }
          final audible = platform.playing.entries.where(
            (event) => event.value,
          );
          expect(audible, hasLength(1));
          expect(audible.single.key, isNot(1));

          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          for (var i = 0; i < 10; i++) {
            await tester.pump(const Duration(milliseconds: 80));
          }
          expect(find.byType(DramaDetailPage), findsOneWidget);
          expect(platform.playing.values, everyElement(isFalse));
        }

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(find.byType(DramaDetailPage), findsNothing);
        expect(platform.playing[1], playingBefore);
        expect(platform.positions[1], const Duration(seconds: 21));
        expect(
          platform.starts.where((event) => event.id == 1),
          hasLength(starts + (playingBefore ? 1 : 0)),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('portrait controls auto-hide while playing and restore on tap', (
    tester,
  ) async {
    await mount(tester);
    await tester.pump(const Duration(seconds: 4));
    expect(find.bySemanticsLabel('清屏观看').hitTestable(), findsNothing);
    expect(find.byKey(const ValueKey('hg-hidden-progress')), findsOneWidget);
    expect(platform.playing[1], isTrue);

    await tapSurface(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.bySemanticsLabel('清屏观看').hitTestable(), findsOneWidget);
    expect(platform.playing[1], isTrue);
  });

  testWidgets('landscape taps toggle controls; play button controls playback', (
    tester,
  ) async {
    await mount(tester, landscape: true);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.bySemanticsLabel('选集').hitTestable(), findsNothing);
    expect(platform.playing[1], isTrue);
    await tapSurface(tester);
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.bySemanticsLabel('选集'), findsOneWidget);
    expect(platform.playing[1], isTrue);
    await tester.tap(find.byKey(const ValueKey('hg-landscape-play-button')));
    await tester.pump(const Duration(seconds: 4));
    expect(platform.playing[1], isFalse);
    expect(find.bySemanticsLabel('选集'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hg-landscape-play-button')));
    await tester.pump();
    expect(platform.playing[1], isTrue);
  });

  testWidgets(
    'mute remains active at the first play after selecting another episode',
    (tester) async {
      await mount(tester, landscape: true, accessible: true);

      Future<void> selectEpisode(String number) async {
        await tester.tap(find.bySemanticsLabel('选集').hitTestable());
        for (var i = 0; i < 7; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        final episode = find.text(number);
        expect(episode, findsOneWidget);
        await tester.ensureVisible(episode);
        await tester.tap(episode.hitTestable());
        for (var i = 0; i < 18; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
      }

      int activePlayer() =>
          platform.playing.entries.singleWhere((e) => e.value).key;
      await tester.tap(find.bySemanticsLabel('静音').hitTestable());
      await tester.pump();
      expect(platform.volumes[activePlayer()], 0);
      expect(find.bySemanticsLabel('取消静音').hitTestable(), findsOneWidget);

      await selectEpisode('2');
      final second = activePlayer();
      expect(platform.sources[second], endsWith('/2.m3u8'));
      final secondStarts = platform.starts.where((event) => event.id == second);
      expect(secondStarts, isNotEmpty);
      expect(secondStarts.map((event) => event.volume), everyElement(0));
      expect(find.bySemanticsLabel('取消静音').hitTestable(), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('取消静音').hitTestable());
      await tester.pump();
      expect(platform.volumes[second], 1);
      await selectEpisode('1');
      expect(platform.sources[activePlayer()], endsWith('/1.m3u8'));
      expect(platform.volumes[activePlayer()], 1);
      expect(find.bySemanticsLabel('静音').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'landscape controls stay visible while using accessibility navigation',
    (tester) async {
      await mount(tester, landscape: true, accessible: true);
      await tester.pump(const Duration(seconds: 5));
      expect(find.bySemanticsLabel('选集'), findsOneWidget);
    },
  );

  testWidgets('landscape controls do not disappear under a held finger', (
    tester,
  ) async {
    await mount(tester, landscape: true);
    final gesture = await tester.startGesture(const Offset(290, 150));
    await tester.pump(const Duration(seconds: 4));
    expect(find.bySemanticsLabel('选集').hitTestable(), findsOneWidget);
    await gesture.up();
    await tester.pump();
  });

  testWidgets(
    'comment sheet closes back to available controls before they auto-hide again',
    (tester) async {
      await mount(tester, landscape: true);
      await tester.tap(find.bySemanticsLabel('评论'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.text('还没有评论'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.bySemanticsLabel('选集').hitTestable(), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.bySemanticsLabel('选集').hitTestable(), findsNothing);
    },
  );

  testWidgets(
    'back in landscape requests portrait rather than leaving player',
    (tester) async {
      await mount(tester, landscape: true);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(getSurface(), findsOneWidget);
      expect(platform.playing[1], isTrue);
      expect(
        systemCalls
            .where(
              (call) => call.method == 'SystemChrome.setPreferredOrientations',
            )
            .last
            .arguments,
        ['DeviceOrientation.portraitUp'],
      );
    },
  );

  for (final landscape in [false, true]) {
    testWidgets(
      'slider seek pauses and resumes after completion (landscape=$landscape)',
      (tester) async {
        await mount(tester, landscape: landscape);
        platform.seekPending = Completer<void>();
        final slider = tester.widget<Slider>(find.byType(Slider).first);
        slider.onChangeStart!(0.5);
        await tester.pump();
        expect(platform.playing[1], isFalse);
        if (landscape) {
          expect(
            find.byKey(const ValueKey('hg-landscape-play-button')),
            findsNothing,
          );
        }
        slider.onChanged!(0.6);
        slider.onChangeEnd!(0.6);
        await tester.pump();
        expect(platform.playing[1], isFalse);
        expect(platform.seeks.last, const Duration(seconds: 72));
        platform.seekPending!.complete();
        await tester.pump();
        await tester.pump();
        expect(platform.playing[1], isTrue);
        if (landscape) {
          expect(
            find.byKey(const ValueKey('hg-landscape-play-button')),
            findsOneWidget,
          );
        }
        expect(tester.widget<Slider>(find.byType(Slider).first).value, 0.6);
      },
    );
  }

  testWidgets('failed horizontal seek restores prior playing intent', (
    tester,
  ) async {
    await mount(tester);
    platform.failSeek = true;
    await tester.dragFrom(const Offset(120, 250), const Offset(130, 0));
    await tester.pump();
    await tester.pump();
    expect(platform.seeks, isNotEmpty);
    expect(platform.playing[1], isTrue);
    expect(find.text('暂时无法跳转，请重试'), findsOneWidget);
  });

  testWidgets('seeking a paused video keeps it paused', (tester) async {
    await mount(tester);
    await tapSurface(tester);
    await tester.pump(const Duration(milliseconds: 350));
    expect(platform.playing[1], isFalse);
    final slider = tester.widget<Slider>(find.byType(Slider).first);
    slider.onChangeStart!(0.3);
    await tester.pump();
    slider.onChangeEnd!(0.3);
    await tester.pump();
    await tester.pump();
    expect(platform.playing[1], isFalse);
  });

  testWidgets(
    'finishing a seek after switching episodes never resumes the departed episode',
    (tester) async {
      await mount(tester);
      platform.seekPending = Completer<void>();
      final slider = tester.widget<Slider>(find.byType(Slider).first);
      slider.onChangeStart!(0.4);
      await tester.pump();
      slider.onChangeEnd!(0.4);
      await tester.pump();
      await tester.dragFrom(const Offset(220, 350), const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 350));
      expect(platform.playing[1], isFalse);
      platform.seekPending!.complete();
      await tester.pump();
      await tester.pump();
      expect(platform.playing[1], isFalse);
      expect(platform.playing.values.where((value) => value).length, 1);
      await tester.pump(const Duration(seconds: 1));
    },
  );

  test('wake lock applies only the latest requested state', () async {
    await HgWakeLockService.update(playing: false, applicationActive: true);
    await HgWakeLockService.update(playing: true, applicationActive: true);
    await HgWakeLockService.update(playing: true, applicationActive: true);
    await HgWakeLockService.update(playing: false, applicationActive: true);
    expect(wakeLockCalls, [false, true, false]);
  });

  testWidgets('screen stays awake only while visible episode is playing', (
    tester,
  ) async {
    await mount(tester);
    expect(HgWakeLockService.requested, isTrue);
    expect(wakeLockCalls.last, isTrue);

    await tapSurface(tester);
    await tester.pump(const Duration(milliseconds: 350));
    expect(platform.playing[1], isFalse);
    expect(HgWakeLockService.requested, isFalse);
    expect(wakeLockCalls.last, isFalse);

    await tester.tap(find.byKey(const ValueKey('hg-playback-play-button')));
    await tester.pump();
    expect(platform.playing[1], isTrue);
    expect(HgWakeLockService.requested, isTrue);
    expect(wakeLockCalls.last, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(HgWakeLockService.requested, isFalse);
    expect(wakeLockCalls.last, isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(HgWakeLockService.requested, isTrue);
    expect(wakeLockCalls.last, isTrue);
  });
}
