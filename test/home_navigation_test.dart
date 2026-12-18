import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/detail_page.dart';
import 'package:guomu/hg/pages/home_page.dart';
import 'package:guomu/hg/pages/search_page.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:guomu/hg/widgets/hg_pressable.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:guomu/hg/widgets/secure_cover.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

HgVideoCard _card(int id) => HgVideoCard(id: id, title: '短剧$id', cover: '');
HgRankItem _rank(int id) => HgRankItem(
  rank: id,
  videoId: id,
  title: '短剧$id',
  cover: '',
  tags: const [],
  score: 9,
  categoryName: '',
  episodeCount: 12,
  isFinished: false,
  metricLabel: '热度',
  metricValue: 500,
);

class _HomeApi extends HgApi {
  _HomeApi() : super(baseUrl: 'https://example.test');

  @override
  Future<HgHomeData> home() async => HgHomeData(featured: [_card(1), _card(2)]);

  @override
  Future<HgPage<HgVideoCard>> feed({
    int page = 1,
    int size = 20,
    String sort = '',
  }) async => HgPage.fromJson({
    'items': [
      for (final id in [2, 3, 4]) {'id': id, 'title': '短剧$id', 'cover': ''},
    ],
  }, HgVideoCard.fromJson);

  @override
  Future<List<HgRankItem>> rank(String kind) async => [
    _rank(1),
    _rank(3),
    _rank(5),
    _rank(6),
  ];

  @override
  Future<HgPage<HgTopic>> topics({int page = 1, int size = 12}) async =>
      HgPage.fromJson({'items': []}, HgTopic.fromJson);

  @override
  Future<List<HgVideoCategory>> videoCategories() async => [];

  @override
  Future<HgVideoDetail> video(int id) async =>
      HgVideoDetail.fromJson({'id': id, 'title': '短剧$id', 'cover': ''});

  @override
  Future<void> prefetchVideoDetails(Iterable<int> ids, {int limit = 6}) async {}

  @override
  Future<List<String>> hotSearchWords() async => [];

  @override
  Future<List<String>> hotSearchTags() async => [];

  @override
  Future<HgPage<HgVideoCard>> homeRecommendationsPage({
    int page = 1,
    int size = 20,
  }) async => HgPage.fromJson({'items': []}, HgVideoCard.fromJson);
}

class _DeferredHomeApi extends _HomeApi {
  _DeferredHomeApi({this.delayOverview = false});

  final bool delayOverview;
  final overview = Completer<HgHomeData>();
  final ranking = Completer<List<HgRankItem>>();
  final topicList = Completer<HgPage<HgTopic>>();

  @override
  Future<HgHomeData> home() => delayOverview ? overview.future : super.home();

  @override
  Future<List<HgRankItem>> rank(String kind) => ranking.future;

  @override
  Future<HgPage<HgTopic>> topics({int page = 1, int size = 12}) =>
      topicList.future;
}

Future<void> _mountDeferredHome(WidgetTester tester, HgApi api) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<HgApi>.value(value: api),
        ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
        ChangeNotifierProvider<HgDownloadManager>(
          create: (_) => HgDownloadManager(api, prefs),
        ),
      ],
      child: const MaterialApp(home: Scaffold(body: HomePage())),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('home content and search open before slow optional sections', (
    tester,
  ) async {
    final api = _DeferredHomeApi();
    await _mountDeferredHome(tester, api);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('精选推荐'), findsOneWidget);
    final search = find.text('搜索短剧、演员或题材');
    expect(search.hitTestable(), findsOneWidget);
    await tester.tap(search);
    await tester.pumpAndSettle();
    final searchPage = find.byType(SearchPage);
    expect(searchPage, findsOneWidget);
    Navigator.of(tester.element(searchPage)).pop();
    await tester.pumpAndSettle();

    api.topicList.complete(
      HgPage.fromJson({
        'items': [
          {'id': 47, 'title': '合成的晚到专题', 'slug': 'later-topic'},
        ],
      }, HgTopic.fromJson),
    );
    await tester.pumpAndSettle();
    expect(api.ranking.isCompleted, isFalse);

    final scrollable = find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('专题推荐'),
      280,
      scrollable: scrollable,
    );
    expect(find.text('专题推荐').hitTestable(), findsOneWidget);
    // The card and its cover fallback both expose the topic name.
    expect(find.text('合成的晚到专题'), findsWidgets);

    api.ranking.completeError(const HgApiException('合成榜单请求失败'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'optional failures are handled even before the overview arrives',
    (tester) async {
      final api = _DeferredHomeApi(delayOverview: true);
      await _mountDeferredHome(tester, api);
      api.ranking.completeError(const HgApiException('合成榜单请求失败'));
      api.topicList.completeError(const HgApiException('合成专题请求失败'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);

      api.overview.complete(HgHomeData(featured: [_card(31)]));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('搜索短剧、演员或题材'), findsOneWidget);
      expect(find.text('精选推荐'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'home search and section actions fit at large system text sizes',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final api = _HomeApi();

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
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(2)),
              child: child!,
            ),
            home: const Scaffold(body: HomePage()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final more = find.widgetWithText(TextButton, '更多推荐');
      expect(more.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(more).top,
        greaterThanOrEqualTo(tester.getRect(find.text('精选推荐')).bottom),
      );
      final label = find.text('搜索短剧、演员或题材');
      expect(label.hitTestable(), findsOneWidget);
      final searchButton = find.ancestor(
        of: label,
        matching: find.byType(HgInkWell),
      );
      expect(tester.getSize(searchButton).height, greaterThan(46));
      await tester.tap(label);
      await tester.pumpAndSettle();
      expect(find.byType(SearchPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final entry in [
    (id: 1, feed: [1, 2], tag: 'home-featured-1'),
    (id: 3, feed: [3, 4], tag: 'home-latest-3'),
    (id: 5, feed: [5, 6], tag: 'home-hot-5'),
  ]) {
    testWidgets(
      'home card ${entry.id} opens matching detail and section feed',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({});
        final api = _HomeApi();
        final auth = AuthController(api, await SharedPreferences.getInstance());
        final downloads = HgDownloadManager(
          api,
          await SharedPreferences.getInstance(),
        );
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider<HgApi>.value(value: api),
              ChangeNotifierProvider.value(value: auth),
              ChangeNotifierProvider.value(value: downloads),
            ],
            child: const MaterialApp(home: Scaffold(body: HomePage())),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        final cover = find.byWidgetPredicate(
          (widget) => widget is Hero && widget.tag == entry.tag,
        );
        final scrollable = find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first;
        for (
          var attempt = 0;
          cover.evaluate().isEmpty && attempt < 12;
          attempt++
        ) {
          await tester.drag(scrollable, const Offset(0, -220));
          await tester.pump(const Duration(milliseconds: 400));
        }
        expect(cover, findsOneWidget);
        await tester.ensureVisible(cover);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(
          find.ancestor(of: cover, matching: find.byType(HgInkWell)).first,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final detail = tester.widget<DramaDetailPage>(
          find.byType(DramaDetailPage),
        );
        expect(detail.videoId, entry.id);
        expect(detail.preloaded?.id, entry.id);
        expect(detail.feedIds, entry.feed);
        expect(detail.heroTag, entry.tag);
        expect(tester.takeException(), isNull);
        if (entry.id == 1) {
          await tester.tap(find.text('追剧'));
          await tester.pumpAndSettle();
          expect(find.text('登录黄果'), findsOneWidget);
          await tester.tapAt(const Offset(195, 80));
          await tester.pumpAndSettle();
          expect(find.text('登录黄果'), findsNothing);
          expect(find.byType(DramaDetailPage), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        Navigator.of(tester.element(find.byType(DramaDetailPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(DramaDetailPage), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('cover transitions respect reduced motion', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: HgCoverImage(url: '', heroTag: 'reduced'),
        ),
      ),
    );
    expect(find.byType(Hero), findsNothing);
  });

  testWidgets('rail cover uses its matching transition tag', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HgVideoRailCard(
            video: _card(1),
            heroTag: 'rail-cover',
            onTap: () {},
          ),
        ),
      ),
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Hero && widget.tag == 'rail-cover',
      ),
      findsOneWidget,
    );
  });
}
