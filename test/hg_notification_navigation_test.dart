import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/app_metadata.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_download_models.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/navigation/hg_route_observer.dart';
import 'package:guomu/hg/pages/detail_page.dart';
import 'package:guomu/hg/pages/downloads_page.dart';
import 'package:guomu/hg/pages/root_shell.dart';
import 'package:guomu/hg/services/hg_announcement_service.dart';
import 'package:guomu/hg/services/hg_notification_service.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _notifications = MethodChannel(
  'dexterous.com/flutter/local_notifications',
);
const _cached = HgDownloadTask(
  videoId: 12,
  title: '仅在本机缓存的短剧',
  cover: '',
  state: '已缓存',
  totalEpisodes: 3,
  episodes: {
    3: HgDownloadedEpisode(
      number: 3,
      directory: '',
      manifestPath: '',
      bytes: 100,
      updatedAt: '',
    ),
  },
);

const _inProgress = HgDownloadTask(
  videoId: 13,
  title: '还在缓存的短剧',
  cover: '',
  state: '等待恢复',
  totalEpisodes: 3,
);

class _Api extends HgApi {
  _Api() : super(baseUrl: 'https://example.test');
  final videoRequests = <int>[];

  @override
  Future<HgHomeData> home() async => const HgHomeData();

  @override
  Future<HgPage<HgVideoCard>> feed({
    int page = 1,
    int size = 20,
    String sort = '',
  }) async => HgPage.fromJson({'items': []}, HgVideoCard.fromJson);

  @override
  Future<List<HgRankItem>> rank(String kind) async => [];

  @override
  Future<HgPage<HgTopic>> topics({int page = 1, int size = 12}) async =>
      HgPage.fromJson({'items': []}, HgTopic.fromJson);

  @override
  Future<List<HgVideoCategory>> videoCategories() async => [];

  @override
  Future<HgVideoDetail> video(int id) async {
    videoRequests.add(id);
    if (id == _cached.videoId || id == _inProgress.videoId) {
      throw const HgApiException('模拟网络离线');
    }
    return HgVideoDetail.fromJson({'id': id, 'title': '收到追更的短剧'});
  }
}

class _Downloads extends HgDownloadManager {
  _Downloads(super.api, super.prefs);
  final loaded = Completer<void>();
  @override
  List<HgDownloadTask> get tasks =>
      loaded.isCompleted ? [_cached, _secondTask] : [];
  HgDownloadTask _secondTask = _inProgress;

  void finishSecondDownload() {
    _secondTask = _inProgress.copyWith(
      state: '已缓存',
      episodes: _cached.episodes,
    );
    notifyListeners();
  }

  @override
  HgDownloadTask? taskFor(int videoId) {
    for (final task in tasks) {
      if (task.videoId == videoId) return task;
    }
    return null;
  }

  @override
  Future<void> restore() => loaded.future;

  @override
  Future<void> checkForUpdates() async {}
}

Map<String, Object> _response(String payload) => {
  'notificationId': 1,
  'notificationResponseType': 0,
  'payload': payload,
};

Future<void> _tapNotification(WidgetTester tester, String payload) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    _notifications.name,
    _notifications.codec.encodeMethodCall(
      MethodCall('didReceiveNotificationResponse', _response(payload)),
    ),
    (_) {},
  );
}

void main() {
  testWidgets(
    'cold download and foreground update notifications open their drama',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_notifications, (call) async {
        return switch (call.method) {
          'initialize' => true,
          'getNotificationAppLaunchDetails' => {
            'notificationLaunchedApp': true,
            'notificationResponse': _response('download:12'),
          },
          _ => throw MissingPluginException(call.method),
        };
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(_notifications, null),
      );

      SharedPreferences.setMockInitialValues({
        'guomu.release.seen': HgAppMetadata.versionLabel,
        'guomu.update.last_checked.v1': DateTime.now().toIso8601String(),
        'guomu.review.prompt.shown.v1': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final api = _Api();
      final auth = AuthController(api, prefs);
      final source = SourceController(prefs);
      final downloads = _Downloads(api, prefs);
      final announcements = HgAnnouncementController(
        prefs,
        fetcher: (_) async => null,
      );
      addTearDown(auth.dispose);
      addTearDown(source.dispose);
      addTearDown(downloads.dispose);
      addTearDown(announcements.dispose);

      // The OS launch payload may arrive before the app has its Navigator.
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      await HgNotificationService.initialize();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<HgApi>.value(value: api),
            ChangeNotifierProvider.value(value: auth),
            ChangeNotifierProvider.value(value: source),
            ChangeNotifierProvider<HgDownloadManager>.value(value: downloads),
            ChangeNotifierProvider.value(value: announcements),
          ],
          child: MaterialApp(
            theme: buildHgTheme(Brightness.light),
            navigatorObservers: [hgRouteObserver],
            home: const RootShell(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      downloads.loaded.complete();
      await tester.pump();
      await tester.pumpAndSettle();

      final detail = find.byType(DramaDetailPage);
      expect(detail, findsOneWidget);
      expect(tester.widget<DramaDetailPage>(detail).videoId, 12);
      expect(find.text('仅在本机缓存的短剧'), findsWidgets);
      expect(find.text('已缓存到本机，可离线观看。'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
      await tester.pumpAndSettle();

      for (final payload in [
        'download:-1',
        'drama:0',
        'drama:13/14',
        'other:13',
      ]) {
        await _tapNotification(tester, payload);
      }
      await tester.pumpAndSettle();
      expect(detail, findsNothing);
      expect(api.videoRequests, [12]);

      await _tapNotification(tester, 'download:13');
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byType(DownloadsPage), findsOneWidget);
      expect(find.text('还在缓存的短剧'), findsOneWidget);
      expect(api.videoRequests, [12]);

      downloads.finishSecondDownload();
      await _tapNotification(tester, 'download:13');
      await tester.pump();
      await tester.pumpAndSettle();
      expect(tester.widget<DramaDetailPage>(detail).videoId, 13);
      expect(find.text('已缓存到本机，可离线观看。'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      // An old download notification can outlive its local task.
      // Keep other cached titles usable without trying the network.
      await _tapNotification(tester, 'download:77');
      await _tapNotification(tester, 'download:77');
      await tester.pumpAndSettle();
      expect(find.byType(DownloadsPage), findsOneWidget);
      expect(detail, findsNothing);
      expect(find.text('通知对应的下载记录已不存在'), findsOneWidget);
      expect(find.text('仅在本机缓存的短剧').hitTestable(), findsOneWidget);
      expect(api.videoRequests, [12, 13]);

      // A deliberate request can still reopen the original online detail.
      await tester.tap(find.text('查看原短剧'));
      await tester.pumpAndSettle();
      expect(tester.widget<DramaDetailPage>(detail).videoId, 77);
      expect(api.videoRequests, [12, 13, 77]);
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(DownloadsPage), findsNothing);
      expect(detail, findsNothing);

      await _tapNotification(tester, 'drama:19');
      await _tapNotification(tester, 'drama:19');
      await tester.pump();
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);
      expect(tester.widget<DramaDetailPage>(detail).videoId, 19);
      expect(find.text('收到追更的短剧'), findsWidgets);
      expect(api.videoRequests, [12, 13, 77, 19]);

      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
}
