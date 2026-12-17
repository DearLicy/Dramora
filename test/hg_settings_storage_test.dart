import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_download_models.dart';
import 'package:guomu/hg/pages/settings_page.dart';
import 'package:guomu/hg/services/hg_announcement_service.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _mib = 1024 * 1024;

class _CacheApi extends HgApi {
  _CacheApi() : super(baseUrl: 'https://example.test');

  int cacheBytes = 2 * _mib;
  int clears = 0;

  @override
  Future<int> cacheSizeBytes() async => cacheBytes;

  @override
  Future<void> clearContentCache() async {
    clears++;
    cacheBytes = 0;
  }
}

class _OfflineDownloads extends HgDownloadManager {
  _OfflineDownloads(super.api, super.prefs);

  int clears = 0;

  @override
  List<HgDownloadTask> get tasks => const [
    HgDownloadTask(
      videoId: 17,
      title: '已下载短剧',
      cover: '',
      state: '已缓存',
      totalEpisodes: 1,
      episodes: {
        1: HgDownloadedEpisode(
          number: 1,
          directory: '',
          manifestPath: '',
          bytes: 64 * _mib,
          updatedAt: '',
        ),
      },
    ),
  ];

  @override
  Future<int> sizeBytes() async => 64 * _mib;

  @override
  Future<void> clear() async {
    clears++;
  }
}

void main() {
  testWidgets(
    'clearable cache and retained offline downloads are shown separately',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final api = _CacheApi();
      final downloads = _OfflineDownloads(api, prefs);
      addTearDown(downloads.dispose);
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

      expect(find.text('2.0 MB'), findsOneWidget);
      expect(find.textContaining('64.0 MB'), findsOneWidget);
      expect(find.text('66.0 MB'), findsNothing);

      await tester.tap(find.text('清除缓存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已下载短剧会保留'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('hg-confirm-sheet-action')));
      await tester.pumpAndSettle();

      expect(find.text('缓存已清除'), findsOneWidget);
      expect(find.textContaining('64.0 MB'), findsOneWidget);
      expect(api.clears, 1);
      expect(downloads.clears, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
