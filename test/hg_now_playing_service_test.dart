import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/services/hg_live_activity_service.dart';
import 'package:guomu/hg/services/hg_now_playing_service.dart';

const _native = MethodChannel('com.guomu.huangguo/nowplaying');
const _artwork = MethodChannel('com.guomu.huangguo/liveactivity');

Future<void> _update(int id, {String cover = '', int second = 0}) =>
    HgNowPlayingService.update(
      title: '短剧$id',
      subtitle: '第 1 集 · 果幕',
      cover: cover,
      position: Duration(seconds: second),
      duration: const Duration(seconds: 50),
      isPlaying: true,
      speed: 1,
      deepLink: 'guomu://video/$id',
      videoId: id,
    );

Object? _value(MethodCall call, String key) => (call.arguments as Map)[key];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    calls.clear();
    messenger.setMockMethodCallHandler(_native, (call) async {
      calls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(_artwork, (call) async {
      if (call.method == 'prepareArtwork') return '/cache/old-cover.jpg';
      return null;
    });
  });

  tearDown(() async {
    await HgNowPlayingService.clear();
    await HgLiveActivityService.resetForTesting();
    messenger.setMockMethodCallHandler(_native, null);
    messenger.setMockMethodCallHandler(_artwork, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'late cover cannot recreate lock-screen playback after clearing',
    () async {
      final started = Completer<void>();
      final cover = Completer<Uint8List>();
      HgLiveActivityService.coverLoaderForTesting = (_) {
        started.complete();
        return cover.future;
      };
      final old = _update(7, cover: 'https://example.test/exited.jpg');
      await started.future;
      await HgNowPlayingService.clear();
      cover.complete(Uint8List.fromList([1, 2, 3]));
      await old;

      expect(calls.map((call) => call.method), ['clear']);

      // A newly opened player can still publish after the old session is cleared.
      await _update(9, second: 3);
      expect(calls.map((call) => call.method), ['clear', 'update']);
      expect(_value(calls.last, 'deepLink'), 'guomu://video/9');
    },
  );

  test(
    'slow old artwork cannot replace the newer episode on the lock screen',
    () async {
      final started = Completer<void>();
      final cover = Completer<Uint8List>();
      HgLiveActivityService.coverLoaderForTesting = (_) {
        started.complete();
        return cover.future;
      };
      final old = _update(
        4,
        cover: 'https://example.test/previous.jpg',
        second: 12,
      );
      await started.future;
      await _update(5, second: 2);
      cover.complete(Uint8List.fromList([1, 2, 3]));
      await old;

      final updates = calls.where((call) => call.method == 'update');
      expect(updates.map((call) => _value(call, 'deepLink')), [
        'guomu://video/5',
      ]);
      expect(_value(updates.single, 'positionMs'), 2000);
    },
  );

  test(
    'the current artwork remains available across progress updates',
    () async {
      var nativePreparations = 0;
      messenger.setMockMethodCallHandler(_artwork, (call) async {
        if (call.method == 'prepareArtwork') {
          nativePreparations++;
          return '/cache/current.jpg';
        }
        return null;
      });
      HgLiveActivityService.coverLoaderForTesting = (_) async =>
          Uint8List.fromList([1]);
      const cover = 'https://example.test/current.jpg';
      await _update(7, cover: cover);
      await _update(7, cover: cover, second: 4);

      expect(nativePreparations, 1);
      expect(calls.map((call) => _value(call, 'artworkPath')), [
        '/cache/current.jpg',
        '/cache/current.jpg',
      ]);
      expect(_value(calls.last, 'positionMs'), 4000);
    },
  );
}
