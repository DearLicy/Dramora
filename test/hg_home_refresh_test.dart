import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/pages/home_page.dart';
import 'package:guomu/hg/pages/topics_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _recoveredTopic = {
  'id': 305,
  'title': '合成恢复专题',
  'slug': 'synthetic-recovered-topic',
  'cover': '',
};

class _HomeResponses {
  final requests = <String>[];
  final unexpected = <String>[];
  String featuredTitle = '合成旧推荐';
  String latestTitle = '合成旧上新';
  bool failOverview = false;
  bool failLatest = false;
  bool emptyOverview = false;
  bool emptyLatest = false;
  bool failTopics = false;
  bool haveTopic = false;
  Map<String, Object> topicSummary = _recoveredTopic;

  int times(String path) => requests.where((value) => value == path).length;

  HgApi createApi() {
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final uri = options.uri;
            final path = uri.path;
            requests.add(path);
            int code = 200;
            Map<String, dynamic> data;
            if (uri.host != 'example.test' || options.method != 'GET') {
              unexpected.add(uri.toString());
              code = 404;
              data = {};
            } else if (path == '/api/home') {
              if (failOverview) code = 503;
              data = {
                'featured': [
                  if (!emptyOverview)
                    {'id': 101, 'title': featuredTitle, 'cover': ''},
                ],
              };
            } else if (path == '/api/videos' &&
                uri.queryParameters['sort'] == 'new') {
              if (failLatest) code = 503;
              data = {
                'items': [
                  if (!emptyLatest)
                    {'id': 202, 'title': latestTitle, 'cover': ''},
                ],
                'total': emptyLatest ? 0 : 1,
              };
            } else if (path == '/api/topics') {
              if (failTopics) code = 503;
              data = {
                'items': [if (haveTopic) topicSummary],
                'total': haveTopic ? 1 : 0,
              };
            } else if (path == '/api/topics/synthetic-recovered-topic') {
              data = {
                'topic': topicSummary,
                'videos': {'items': <Object>[]},
              };
            } else if (path == '/api/ranks/hot' ||
                path == '/api/site/categories/video') {
              data = {'items': <Object>[]};
            } else if (path == '/api/videos/101' || path == '/api/videos/202') {
              data = {
                'id': int.parse(uri.pathSegments.last),
                'title': '合成预加载详情',
                'cover': '',
              };
            } else {
              unexpected.add(uri.toString());
              code = 404;
              data = {};
            }
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: code,
                data: {'status': 1, 'data': data},
              ),
            );
          },
        ),
      );
    addTearDown(() => dio.close(force: true));
    return HgApi(baseUrl: 'https://example.test', dio: dio);
  }
}

Future<void> _mount(WidgetTester tester, _HomeResponses responses) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final api = responses.createApi();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<HgApi>.value(value: api),
        ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
      ],
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: const Scaffold(body: HomePage()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 750));
  await tester.pumpAndSettle();
}

Future<void> _pull(WidgetTester tester, {Finder? page}) async {
  final scroll = find.descendant(
    of: page ?? find.byType(HomePage),
    matching: find.byType(CustomScrollView),
  );
  await tester.dragFrom(
    tester.getTopLeft(scroll) + const Offset(190, 100),
    const Offset(0, 460),
  );
  await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 750));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a failed home topics section can be retried without reloading home', (
    tester,
  ) async {
    final fixture = _HomeResponses()..failTopics = true;
    await _mount(tester, fixture);
    expect(find.text('合成旧推荐'), findsWidgets);
    expect(find.text('合成旧上新'), findsWidgets);
    expect(find.text('重试加载首页'), findsNothing);
    expect(fixture.times('/api/topics'), 1);

    final scroll = find.descendant(
      of: find.byType(HomePage),
      matching: find.byType(CustomScrollView),
    );
    final scrollable = find.descendant(
      of: scroll,
      matching: find.byType(Scrollable),
    ).first;
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final retry = find.text('专题加载失败，重试').hitTestable();
    expect(retry, findsOneWidget, reason: '仅专题失败时，首页应提供专题自己的重试');

    fixture.failTopics = false;
    fixture.haveTopic = true;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(fixture.times('/api/topics'), 2);
    expect(fixture.times('/api/home'), 1);
    expect(fixture.times('/api/videos'), 1);
    expect(fixture.times('/api/ranks/hot'), 1);
    expect(fixture.times('/api/site/categories/video'), 1);

    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final topic = find.text('合成恢复专题').hitTestable();
    expect(topic, findsWidgets);
    await tester.tap(topic.first);
    await tester.pumpAndSettle();
    final detail = find.byType(TopicDetailPage);
    expect(
      tester.widget<TopicDetailPage>(detail).topic.slug,
      'synthetic-recovered-topic',
    );
    expect(fixture.times('/api/topics/synthetic-recovered-topic'), 1);
    await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded).hitTestable());
    await tester.pumpAndSettle();
    expect(topic, findsWidgets);
    expect(fixture.times('/api/topics'), 2);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a successful empty home topics section does not offer retry', (
    tester,
  ) async {
    final fixture = _HomeResponses();
    await _mount(tester, fixture);
    expect(fixture.times('/api/topics'), 1);
    expect(find.text('专题加载失败，重试'), findsNothing);
    expect(find.text('合成旧推荐'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('topic directory refresh reads fresh data and can retry a 503', (
    tester,
  ) async {
    final fixture = _HomeResponses()..haveTopic = true;
    await _mount(tester, fixture);
    final homeScroll = find.descendant(
      of: find.byType(HomePage),
      matching: find.byType(CustomScrollView),
    );
    final homeScrollable = find.descendant(
      of: homeScroll,
      matching: find.byType(Scrollable),
    ).first;
    final homePosition = tester.state<ScrollableState>(homeScrollable).position;
    homePosition.jumpTo(homePosition.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部专题').hitTestable());
    await tester.pumpAndSettle();

    final directory = find.byType(TopicsPage);
    final oldTopic = find.descendant(
      of: directory,
      matching: find.text('合成恢复专题'),
    ).hitTestable();
    expect(oldTopic, findsWidgets);
    expect(fixture.times('/api/topics'), 2);

    fixture.failTopics = true;
    await _pull(tester, page: directory);
    final retry = find.text('刷新失败，重试').hitTestable();
    expect(fixture.times('/api/topics'), 3);
    expect(oldTopic, findsWidgets);
    expect(retry, findsOneWidget);

    fixture.failTopics = false;
    fixture.topicSummary = {..._recoveredTopic, 'title': '合成刷新后专题'};
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(fixture.times('/api/topics'), 4);
    expect(oldTopic, findsNothing);
    expect(find.text('合成刷新后专题').hitTestable(), findsWidgets);
    expect(retry, findsNothing);

    fixture.haveTopic = false;
    await _pull(tester, page: directory);
    expect(fixture.times('/api/topics'), 5);
    expect(find.text('暂时没有专题'), findsOneWidget);
    expect(retry, findsNothing);
    expect(fixture.times('/api/home'), 1);
    expect(fixture.times('/api/videos'), 1);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('topic routes expose a named back action to accessibility', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final fixture = _HomeResponses()..haveTopic = true;
      await _mount(tester, fixture);

      final home = find.byType(HomePage);
      final scroll = find.descendant(
        of: home,
        matching: find.byType(CustomScrollView),
      );
      final scrollable = find.descendant(
        of: scroll,
        matching: find.byType(Scrollable),
      ).first;
      final position = tester.state<ScrollableState>(scrollable).position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();

      final allTopics = find.text('全部专题').hitTestable();
      expect(allTopics, findsOneWidget);
      await tester.tap(allTopics);
      await tester.pumpAndSettle();

      Finder checkBack(Finder route) {
        final back = find.descendant(
          of: route,
          matching: find.byTooltip('返回'),
        ).hitTestable();
        expect(back, findsOneWidget);
        final data = tester.getSemantics(back).getSemanticsData();
        expect(data.tooltip, '返回');
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        return back;
      }

      final directory = find.byType(TopicsPage);
      checkBack(directory);
      final featured = find.text('合成恢复专题').hitTestable();
      expect(featured, findsWidgets);
      await tester.tap(featured.last);
      await tester.pumpAndSettle();

      final detail = find.byType(TopicDetailPage);
      expect(detail, findsOneWidget);
      await tester.tap(checkBack(detail));
      await tester.pumpAndSettle();
      expect(detail, findsNothing);
      expect(directory, findsOneWidget);
      expect(featured, findsWidgets);

      await tester.tap(checkBack(directory));
      await tester.pumpAndSettle();
      expect(directory, findsNothing);
      expect(home, findsOneWidget);
      expect(allTopics, findsOneWidget);
      expect(fixture.unexpected, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('cold home with two failed feeds offers in-place core retry', (
    tester,
  ) async {
    final fixture = _HomeResponses()
      ..failOverview = true
      ..failLatest = true;
    await _mount(tester, fixture);
    expect(fixture.times('/api/home'), 1);
    expect(fixture.times('/api/videos'), 1);
    expect(find.text('搜索短剧、演员或题材').hitTestable(), findsOneWidget);
    expect(find.text('题材标签').hitTestable(), findsOneWidget);
    expect(find.text('合成旧推荐'), findsNothing);
    expect(find.text('合成旧上新'), findsNothing);
    final retry = find.text('重试加载首页').hitTestable();
    expect(retry, findsOneWidget, reason: '冷启动两项核心请求都失败应有就地重试');

    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retry, findsOneWidget);
    expect(fixture.times('/api/home'), 2);
    expect(fixture.times('/api/videos'), 2);
    expect(find.text('搜索短剧、演员或题材').hitTestable(), findsOneWidget);

    fixture.failOverview = false;
    fixture.failLatest = false;
    fixture.featuredTitle = '合成恢复后的推荐';
    fixture.latestTitle = '合成恢复后的上新';
    await tester.tap(retry);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 750));
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(fixture.times('/api/home'), 3);
    expect(fixture.times('/api/videos'), 3);
    expect(find.text('合成恢复后的推荐'), findsWidgets);
    expect(find.text('合成恢复后的上新'), findsWidgets);
    expect(find.text('题材标签').hitTestable(), findsOneWidget);
    expect(fixture.times('/api/ranks/hot'), 1);
    expect(fixture.times('/api/topics'), 1);
    expect(fixture.times('/api/site/categories/video'), 1);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final (failOverview, failLatest) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
      'available empty home is not a total failure ($failOverview, $failLatest)',
      (tester) async {
        final fixture = _HomeResponses()
          ..emptyOverview = true
          ..emptyLatest = true
          ..failOverview = failOverview
          ..failLatest = failLatest;
        await _mount(tester, fixture);
        expect(fixture.times('/api/home'), 1);
        expect(fixture.times('/api/videos'), 1);
        expect(find.text('重试加载首页'), findsNothing);
        expect(find.text('搜索短剧、演员或题材').hitTestable(), findsOneWidget);
        expect(find.text('题材标签').hitTestable(), findsOneWidget);
        expect(fixture.unexpected, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a failed warm home refresh does not show the cold retry', (
    tester,
  ) async {
    final fixture = _HomeResponses();
    await _mount(tester, fixture);
    fixture.failOverview = true;
    fixture.failLatest = true;
    await _pull(tester);
    expect(fixture.times('/api/home'), 2);
    expect(fixture.times('/api/videos'), 2);
    expect(find.text('合成旧推荐'), findsWidgets);
    expect(find.text('合成旧上新'), findsWidgets);
    expect(find.text('重试加载首页'), findsNothing);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('explicit home pull refresh requests both cached core feeds', (
    tester,
  ) async {
    final fixture = _HomeResponses();
    await _mount(tester, fixture);
    expect(find.text('合成旧推荐'), findsWidgets);
    expect(find.text('合成旧上新'), findsWidgets);
    expect(fixture.times('/api/home'), 1);
    expect(fixture.times('/api/videos'), 1);

    fixture.featuredTitle = '合成刷新推荐';
    fixture.latestTitle = '合成刷新上新';
    await _pull(tester);
    expect(fixture.times('/api/home'), 2, reason: '下拉应重新请求已缓存的首页概览');
    expect(fixture.times('/api/videos'), 2, reason: '下拉应重新请求已缓存的最近上新');
    expect(find.text('合成旧推荐'), findsNothing);
    expect(find.text('合成旧上新'), findsNothing);
    expect(find.text('合成刷新推荐'), findsWidgets);
    expect(find.text('合成刷新上新'), findsWidgets);
    expect(fixture.times('/api/ranks/hot'), 1);
    expect(fixture.times('/api/topics'), 1);
    expect(fixture.times('/api/site/categories/video'), 1);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('partially failed home refresh keeps the last good newest cards', (
    tester,
  ) async {
    final fixture = _HomeResponses();
    await _mount(tester, fixture);
    expect(find.text('合成旧上新'), findsWidgets);
    fixture.featuredTitle = '合成刷新推荐';
    fixture.latestTitle = '合成恢复上新';
    fixture.failLatest = true;
    await _pull(tester);

    expect(fixture.times('/api/home'), 2);
    expect(fixture.times('/api/videos'), 2);
    expect(find.text('合成刷新推荐'), findsWidgets);
    expect(find.text('合成旧上新'), findsWidgets);
    expect(find.text('合成恢复上新'), findsNothing);
    expect(find.text('搜索短剧、演员或题材').hitTestable(), findsOneWidget);
    expect(find.text('题材标签').hitTestable(), findsOneWidget);

    fixture.failLatest = false;
    await _pull(tester);
    expect(fixture.times('/api/home'), 3);
    expect(fixture.times('/api/videos'), 3);
    expect(find.text('合成旧上新'), findsNothing);
    expect(find.text('合成恢复上新'), findsWidgets);
    expect(fixture.times('/api/ranks/hot'), 1);
    expect(fixture.times('/api/topics'), 1);
    expect(fixture.times('/api/site/categories/video'), 1);
    expect(fixture.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
