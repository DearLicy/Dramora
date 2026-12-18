import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/app_metadata.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/navigation/hg_route_observer.dart';
import 'package:guomu/hg/pages/announcements_page.dart';
import 'package:guomu/hg/pages/root_shell.dart';
import 'package:guomu/hg/services/hg_announcement_service.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _announcementId = 'simulated-unread-notice';
const _title = '合成维护公告';

class _Api extends HgApi {
  _Api() : super(baseUrl: 'https://example.test');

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
}

class _Downloads extends HgDownloadManager {
  _Downloads(super.api, super.prefs);

  @override
  Future<void> checkForUpdates() async {}
}

void main() {
  testWidgets(
    'dismissing a startup notice leaves it unread until explicit acknowledgement',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final feed = jsonEncode({
        'schema_version': 1,
        'updated_at': '2020-01-01T00:00:00Z',
        'announcements': [
          {
            'id': _announcementId,
            'type': 'notice',
            'priority': 'normal',
            'title': _title,
            'body': '这是用来验证未读状态的模拟维护说明。',
            'published_at': '2020-01-01T00:00:00Z',
          },
        ],
      });
      final now = DateTime.now().toIso8601String();
      SharedPreferences.setMockInitialValues({
        'guomu.release.seen': HgAppMetadata.versionLabel,
        'guomu.update.last_checked.v1': now,
        'guomu.review.prompt.shown.v1': true,
        HgAnnouncementController.cacheKey: feed,
        HgAnnouncementController.lastCheckedKey: now,
      });
      final prefs = await SharedPreferences.getInstance();
      final api = _Api();
      final announcements = HgAnnouncementController(
        prefs,
        fetcher: (_) async => feed,
      );
      final navigator = GlobalKey<NavigatorState>();
      addTearDown(announcements.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<HgApi>.value(value: api),
            ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
            ChangeNotifierProvider(create: (_) => SourceController(prefs)),
            ChangeNotifierProvider<HgDownloadManager>(
              create: (_) => _Downloads(api, prefs),
            ),
            ChangeNotifierProvider.value(value: announcements),
          ],
          child: MaterialApp(
            theme: buildHgTheme(Brightness.light),
            navigatorKey: navigator,
            navigatorObservers: [hgRouteObserver],
            home: const RootShell(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text(_title), findsOneWidget);

      await tester.tapAt(const Offset(20, 80));
      await tester.pumpAndSettle();
      expect(find.text(_title), findsNothing);
      expect(announcements.isAcknowledged(_announcementId), isFalse);
      expect(announcements.unreadCount, 1);
      expect(prefs.getString(HgAnnouncementController.acknowledgedKey), isNull);

      // Returning to the home route in the same process must not reopen a
      // dismissal, but the announcement center can still show the full notice.
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const AnnouncementsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('未读'), findsOneWidget);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text(_title), findsNothing);

      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const AnnouncementsPage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_title));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('下次再通知我'));
      await tester.tap(find.text('下次再通知我'));
      await tester.pumpAndSettle();
      expect(find.text('已读'), findsOneWidget);
      expect(announcements.unreadCount, 0);
      expect(
        prefs.getString(HgAnnouncementController.acknowledgedKey),
        contains(_announcementId),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
}
