import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/app_metadata.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/navigation/hg_route_observer.dart';
import 'package:guomu/hg/pages/root_shell.dart';
import 'package:guomu/hg/pages/search_page.dart';
import 'package:guomu/hg/services/hg_announcement_service.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _launchKey = 'guomu.review.prompt.launches.v1';
const _shownKey = 'guomu.review.prompt.shown.v1';
const _title = '果幕用着还顺手吗？';
const _announcementFeed =
    '{"schema_version":1,"updated_at":"2020-01-01T00:00:00Z","announcements":[]}';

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
  Future<HgPage<HgVideoCard>> homeRecommendationsPage({
    int page = 1,
    int size = 20,
  }) async => HgPage.fromJson({'items': []}, HgVideoCard.fromJson);

  @override
  Future<List<HgRankItem>> rank(String kind) async => [];

  @override
  Future<HgPage<HgTopic>> topics({int page = 1, int size = 12}) async =>
      HgPage.fromJson({'items': []}, HgTopic.fromJson);

  @override
  Future<List<HgVideoCategory>> videoCategories() async => [];

  @override
  Future<List<String>> hotSearchWords() async => [];

  @override
  Future<List<String>> hotSearchTags() async => [];

  @override
  Future<List<String>> searchSuggestions(String keyword) async => [];
}

class _Downloads extends HgDownloadManager {
  _Downloads(super.api, super.prefs);

  @override
  Future<void> checkForUpdates() async {}
}

Future<SharedPreferences> _startThirdLaunch(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

  final now = DateTime.now().toIso8601String();
  SharedPreferences.setMockInitialValues({
    _launchKey: 2,
    'guomu.release.seen': HgAppMetadata.versionLabel,
    'guomu.update.last_checked.v1': now,
    HgAnnouncementController.cacheKey: _announcementFeed,
    HgAnnouncementController.lastCheckedKey: now,
  });
  final prefs = await SharedPreferences.getInstance();
  final api = _Api();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<HgApi>.value(value: api),
        ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
        ChangeNotifierProvider(create: (_) => SourceController(prefs)),
        ChangeNotifierProvider<HgDownloadManager>(
          create: (_) => _Downloads(api, prefs),
        ),
        ChangeNotifierProvider(
          create: (_) => HgAnnouncementController(
            prefs,
            fetcher: (_) async => _announcementFeed,
          ),
        ),
      ],
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        navigatorObservers: [hgRouteObserver],
        home: const RootShell(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();
  expect(prefs.getInt(_launchKey), 3);
  expect(find.text(_title), findsNothing);
  return prefs;
}

Future<void> _reachPromptTime(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 18));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('startup review never covers a search already in progress', (
    tester,
  ) async {
    final prefs = await _startThirdLaunch(tester);
    await tester.tap(find.text('搜索短剧、演员或题材'));
    await tester.pumpAndSettle();
    final search = find.byType(SearchPage);
    expect(search, findsOneWidget);
    await tester.enterText(find.byType(TextField), '合成搜索词');
    await _reachPromptTime(tester);

    expect(find.text(_title), findsNothing);
    expect(find.text('合成搜索词'), findsOneWidget);
    expect(prefs.getBool(_shownKey) ?? false, isFalse);

    Navigator.of(tester.element(search)).pop();
    await tester.pumpAndSettle();
    expect(find.text(_title), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('startup review does not cover a different main tab', (
    tester,
  ) async {
    final prefs = await _startThirdLaunch(tester);
    await tester.tap(find.text('榜单'));
    await tester.pumpAndSettle();
    expect(find.text('热播榜'), findsOneWidget);
    await _reachPromptTime(tester);

    expect(find.text(_title), findsNothing);
    expect(find.text('热播榜'), findsOneWidget);
    expect(prefs.getBool(_shownKey) ?? false, isFalse);
  });

  testWidgets('startup review is skipped while app is inactive', (
    tester,
  ) async {
    final prefs = await _startThirdLaunch(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await _reachPromptTime(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(find.text(_title), findsNothing);
    expect(prefs.getBool(_shownKey) ?? false, isFalse);
  });

  testWidgets('startup review is shown on eligible foreground home', (
    tester,
  ) async {
    final prefs = await _startThirdLaunch(tester);
    await _reachPromptTime(tester);

    expect(find.text(_title), findsOneWidget);
    expect(prefs.getBool(_shownKey), isTrue);
    await tester.ensureVisible(find.text('以后再说'));
    await tester.tap(find.text('以后再说'));
    await tester.pumpAndSettle();
    expect(find.text(_title), findsNothing);
  });
}
