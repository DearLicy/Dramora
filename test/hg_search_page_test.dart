import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/detail_page.dart';
import 'package:guomu/hg/pages/search_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:guomu/hg/utils/hg_local_history.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Controls platform write order without changing the app's dependencies.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

HgPage<HgVideoCard> _page(List<int> ids, {int page = 1, int pages = 1}) =>
    HgPage(
      items: [
        for (final id in ids) HgVideoCard(id: id, title: '短剧$id', cover: ''),
      ],
      pagination: HgPagination(page: page, pages: pages),
    );

class _SearchApi extends HgApi {
  _SearchApi() : super(baseUrl: 'https://example.test');
  final requests = <(String, int)>[];
  final pending = <Completer<HgPage<HgVideoCard>>>[];
  final suggestions = <String, Completer<List<String>>>{};
  final recommendations = Completer<HgPage<HgVideoCard>>();

  @override
  Future<List<String>> hotSearchWords() async => ['都市'];
  @override
  Future<List<String>> hotSearchTags() async => ['逆袭'];
  @override
  Future<HgPage<HgVideoCard>> homeRecommendationsPage({
    int page = 1,
    int size = 20,
  }) => recommendations.future;
  @override
  Future<List<String>> searchSuggestions(String keyword) =>
      (suggestions[keyword] ??= Completer<List<String>>()).future;
  @override
  Future<HgPage<HgVideoCard>> search(
    String keyword, {
    int page = 1,
    int size = 20,
  }) {
    requests.add((keyword, page));
    final result = Completer<HgPage<HgVideoCard>>();
    pending.add(result);
    return result.future;
  }

  @override
  Future<HgVideoDetail> video(int id) async =>
      HgVideoDetail.fromJson({'id': id, 'title': '短剧$id', 'cover': ''});
}

const _searchHistoryKey = 'guomu.search.history';

class _DelayedHistoryStore extends InMemorySharedPreferencesStore {
  _DelayedHistoryStore()
    : super.withData({
        'flutter.$_searchHistoryKey': ['待清空的搜索词'],
      });

  final removes = <Completer<bool>>[];
  final updates = <List<String>>[];

  @override
  Future<bool> remove(String key) async {
    if (key != 'flutter.$_searchHistoryKey') return super.remove(key);
    final removal = Completer<bool>();
    removes.add(removal);
    if (!await removal.future) return false;
    return super.remove(key);
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key == 'flutter.$_searchHistoryKey') {
      updates.add(List<String>.from(value as List));
    }
    return super.setValue(valueType, key, value);
  }
}

Future<({SharedPreferences prefs, _DelayedHistoryStore store})>
_historyFixture() async {
  final previous = SharedPreferencesStorePlatform.instance;
  final store = _DelayedHistoryStore();
  SharedPreferences.resetStatic();
  SharedPreferencesStorePlatform.instance = store;
  addTearDown(() {
    SharedPreferencesStorePlatform.instance = previous;
    SharedPreferences.resetStatic();
  });
  return (prefs: await SharedPreferences.getInstance(), store: store);
}

Future<void> _mount(
  WidgetTester tester,
  HgApi api, {
  bool dark = false,
  SharedPreferences? preferences,
  Size viewport = const Size(390, 844),
  TargetPlatform? platform,
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  if (preferences == null) SharedPreferences.setMockInitialValues({});
  final prefs = preferences ?? await SharedPreferences.getInstance();
  final auth = AuthController(api, prefs);
  final downloads = HgDownloadManager(api, prefs);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<HgApi>.value(value: api),
        ChangeNotifierProvider.value(value: auth),
        ChangeNotifierProvider.value(value: downloads),
      ],
      child: MaterialApp(
        theme: buildHgTheme(
          dark ? Brightness.dark : Brightness.light,
        ).copyWith(platform: platform),
        home: const SearchPage(),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _submit(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
}

List<int> _shown(WidgetTester tester) => tester
    .widgetList<HgVideoGridCard>(find.byType(HgVideoGridCard))
    .map((card) => card.video.id)
    .toList();

typedef _DioReply = ({int status, Map<String, dynamic> body});

_DioReply _success(Map<String, dynamic> data) =>
    (status: 200, body: {'status': 1, 'data': data});

const _unavailable = (status: 503, body: {'status': 0});

HgApi _realApi(
  FutureOr<_DioReply> Function(Uri uri) respond, {
  SharedPreferences? preferences,
}) {
  final dio = Dio();
  addTearDown(() => dio.close(force: true));
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) async {
        final reply = await respond(options.uri);
        handler.resolve(
          Response<dynamic>(
            requestOptions: options,
            statusCode: reply.status,
            data: reply.body,
          ),
        );
      },
    ),
  );
  return HgApi(
    baseUrl: 'https://example.test',
    dio: dio,
    preferences: preferences,
  );
}

void main() {
  testWidgets('a slow history clear cannot erase the next search', (
    tester,
  ) async {
    final fixture = await _historyFixture();
    final api = _SearchApi()..recommendations.complete(_page([]));
    await _mount(tester, api, preferences: fixture.prefs);
    await tester.pumpAndSettle();
    expect(find.text('待清空的搜索词'), findsOneWidget);
    await tester.tap(find.text('清空'));
    await tester.pump();
    expect(fixture.store.removes, hasLength(1));

    await _submit(tester, '新搜索词');
    api.pending.single.complete(_page([9]));
    await tester.pumpAndSettle();
    expect(_shown(tester), [9]);
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle();
    expect(find.text('待清空的搜索词'), findsNothing);
    expect(find.text('新搜索词'), findsOneWidget);
    expect(fixture.store.updates, isEmpty);

    fixture.store.removes.single.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('新搜索词'), findsOneWidget);
    expect(fixture.store.updates, [
      ['新搜索词'],
    ]);
    await fixture.prefs.reload();
    expect(fixture.prefs.getStringList(_searchHistoryKey), ['新搜索词']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed history deletion keeps the visible list and can retry', (
    tester,
  ) async {
    final fixture = await _historyFixture();
    final api = _SearchApi()..recommendations.complete(_page([]));
    await _mount(tester, api, preferences: fixture.prefs);
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空'));
    await tester.pump();
    fixture.store.removes.single.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('搜索记录未能清空，请重试'), findsOneWidget);
    expect(find.text('待清空的搜索词'), findsOneWidget);

    await tester.tap(find.text('清空'));
    await tester.pump();
    fixture.store.removes.last.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('待清空的搜索词'), findsNothing);
    await fixture.prefs.reload();
    expect(fixture.prefs.getStringList(_searchHistoryKey), isNull);
    expect(tester.takeException(), isNull);
  });

  for (final tagsAvailable in [true, false]) {
    testWidgets(
      'search remains usable when discovery fails (tags: $tagsAvailable)',
      (tester) async {
        final requests = <Uri>[];
        final api = _realApi((uri) {
          requests.add(uri);
          return switch (uri.path) {
            '/api/search/tags/hot' when tagsAvailable => _success({
              'items': [
                {'name': '合成热门题材'},
              ],
            }),
            '/api/search' => _success({
              'items': [
                {'id': 402, 'title': '合成手动搜索结果'},
              ],
              'pagination': {'page': 1, 'pages': 1, 'total': 1},
            }),
            _ => _unavailable,
          };
        });
        await _mount(tester, api);
        await tester.pumpAndSettle();

        expect(
          requests.map((uri) => uri.path),
          unorderedEquals([
            '/api/search/hot',
            '/api/search/tags/hot',
            '/api/home/recommends',
          ]),
        );
        expect(find.byType(HgLoading), findsNothing);
        expect(
          find.text('合成热门题材'),
          tagsAvailable ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);

        await _submit(tester, '合成查询');
        await tester.pumpAndSettle();
        expect(requests.last.queryParameters['q'], '合成查询');
        expect(_shown(tester), [402]);
        expect(tester.takeException(), isNull);
      },
    );
  }

  test('failed cached reads share a request and can retry cleanly', () async {
    var calls = 0;
    final started = Completer<void>();
    final respond = Completer<void>();
    final api = _realApi((uri) async {
      expect(uri.path, '/api/search/hot');
      calls++;
      if (calls > 1) {
        return _success({
          'items': [
            {'word': '合成恢复热搜'},
          ],
        });
      }
      started.complete();
      await respond.future;
      return _unavailable;
    });

    final expectedFailure = throwsA(
      isA<HgApiException>().having((err) => err.statusCode, 'status', 503),
    );
    final failures = Future.wait([
      expectLater(api.hotSearchWords(), expectedFailure),
      expectLater(api.hotSearchWords(), expectedFailure),
    ]);
    await started.future;
    respond.complete();
    await failures;
    expect(calls, 1);

    expect(await api.hotSearchWords(), ['合成恢复热搜']);
    expect(await api.hotSearchWords(), ['合成恢复热搜']);
    expect(calls, 2);
  });

  test('failed background refresh keeps stale cached search words', () async {
    const cacheKey = 'guomu.content.cache.v2.search:hot:words';
    SharedPreferences.setMockInitialValues({
      cacheKey: jsonEncode({
        'expires_at': 1,
        'data': {
          'items': [
            {'word': '合成离线热搜'},
          ],
        },
      }),
    });
    final prefs = await SharedPreferences.getInstance();
    var calls = 0;
    final started = Completer<void>();
    final fail = Completer<void>();
    final retryStarted = Completer<void>();
    final recover = Completer<void>();
    final api = _realApi((uri) async {
      expect(uri.path, '/api/search/hot');
      calls++;
      if (calls == 1) {
        started.complete();
        await fail.future;
        return _unavailable;
      }
      retryStarted.complete();
      await recover.future;
      return _success({
        'items': [
          {'word': '合成恢复热搜'},
        ],
      });
    }, preferences: prefs);

    expect(await api.hotSearchWords(), ['合成离线热搜']);
    await started.future;
    fail.complete();

    // Wait for Dio's queued response and the failed refresh to settle, while
    // reads continue to serve stale data and at most one retry can start.
    for (var i = 0; i < 16 && !retryStarted.isCompleted; i++) {
      await Future<void>.delayed(Duration.zero);
      expect(await api.hotSearchWords(), ['合成离线热搜']);
    }
    expect(retryStarted.isCompleted, isTrue);
    expect(prefs.getString(cacheKey), contains('合成离线热搜'));
    recover.complete();
    for (
      var i = 0;
      i < 16 && !prefs.getString(cacheKey)!.contains('合成恢复热搜');
      i++
    ) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(await api.hotSearchWords(), ['合成恢复热搜']);
    expect(calls, 2);
  });

  for (final viewport in [const Size(390, 844), const Size(1360, 900)]) {
    testWidgets('search stays centered and readable at ${viewport.width}px', (
      tester,
    ) async {
      final api = _SearchApi();
      await _mount(tester, api, viewport: viewport);
      final screen = find.byType(Scaffold);
      final expectedWidth = viewport.width < 920 ? viewport.width : 920.0;
      expect(tester.getSize(screen).width, expectedWidth);
      expect(tester.getCenter(screen).dx, viewport.width / 2);
      expect(tester.getSize(screen).height, viewport.height);

      await _submit(tester, '宽屏搜索');
      final loadingGrid = find.byType(GridView);
      final loadingDelegate = tester.widget<GridView>(loadingGrid).gridDelegate;
      final loadingWidth = tester.getSize(loadingGrid).width;
      expect(loadingWidth, expectedWidth - 32);

      api.pending.single.complete(_page([1]));
      await tester.pumpAndSettle();
      final resultGrid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      expect(resultGrid.gridDelegate, same(loadingDelegate));
      expect(_shown(tester), [1]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('desktop search accepts immediate keyboard input on open', (
    tester,
  ) async {
    final api = _SearchApi();
    await _mount(
      tester,
      api,
      viewport: const Size(1360, 900),
      platform: TargetPlatform.linux,
    );
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue);

    tester.testTextInput.enterText('桌面键盘');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(api.requests, [('桌面键盘', 1)]);
    api.pending.single.complete(_page([1]));
    await tester.pumpAndSettle();
    expect(_shown(tester), [1]);
  });

  testWidgets('phone search does not open the keyboard without a tap', (
    tester,
  ) async {
    await _mount(tester, _SearchApi(), platform: TargetPlatform.iOS);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(field.focusNode!.hasFocus, isTrue);
  });

  testWidgets('newer search wins over a late response for a previous query', (
    tester,
  ) async {
    HgLocalHistory.resetQueueForTesting();
    final api = _SearchApi();
    await _mount(tester, api);
    await _submit(tester, '旧关键词');
    await _submit(tester, '新关键词');
    api.pending[1].complete(_page([2]));
    await tester.pump();
    expect(_shown(tester), [2]);
    api.pending[0].complete(_page([1]));
    await tester.pump();
    expect(_shown(tester), [2]);
    expect(find.text('「新关键词」的搜索结果'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'clearing an in-flight search ignores its late error and keeps input focus',
    (tester) async {
      final api = _SearchApi();
      await _mount(tester, api);
      await _submit(tester, '待返回');
      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pump();
      api.pending.single.completeError(Exception('late failure'));
      await tester.pump();
      expect(find.byType(HgErrorState), findsNothing);
      expect(find.byType(HgLoading), findsNothing);
      expect(_shown(tester), isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'editing a submitted query shows readable dark suggestions and ignores late suggestions after submit',
    (tester) async {
      final api = _SearchApi();
      await _mount(tester, api, dark: true);
      await _submit(tester, '已提交');
      api.pending.single.complete(_page([1]));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '新');
      await tester.pump(const Duration(milliseconds: 300));
      api.suggestions['新']!.complete(['新联想词']);
      await tester.pump();
      await tester.pump();
      final suggestion = tester.widget<Text>(find.text('新联想词'));
      expect(
        suggestion.style!.color,
        buildHgTheme(Brightness.dark).colorScheme.onSurface,
      );
      await tester.enterText(find.byType(TextField), '新词');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      api.suggestions['新词']!.complete(['过期联想词']);
      api.pending.last.complete(_page([2]));
      await tester.pump();
      expect(find.text('过期联想词'), findsNothing);
      expect(_shown(tester), [2]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'refreshing the same search keeps its results and retries page one',
    (tester) async {
      final api = _SearchApi();
      await _mount(tester, api);
      await _submit(tester, '合成原关键词');
      api.pending.single.complete(_page([41, 42], pages: 2));
      await tester.pump();
      expect(api.requests, [('合成原关键词', 1), ('合成原关键词', 2)]);
      api.pending.last.completeError(
        const HgApiException('合成翻页失败', statusCode: 503),
      );
      await tester.pumpAndSettle();
      expect(_shown(tester), [41, 42]);
      final paginationRetry = find.text('加载中断，点此重试');
      expect(paginationRetry.hitTestable(), findsOneWidget);

      await tester.tap(find.text('搜索').hitTestable());
      await tester.pump();
      expect(api.requests, [('合成原关键词', 1), ('合成原关键词', 2), ('合成原关键词', 1)]);
      expect(paginationRetry, findsNothing);
      expect(
        _shown(tester),
        [41, 42],
        reason:
            'Refreshing a query should not remove its already readable cards',
      );
      api.pending.last.completeError(
        const HgApiException('合成重新搜索失败', statusCode: 503),
      );
      await tester.pumpAndSettle();
      expect(_shown(tester), [41, 42]);
      expect(find.byType(HgErrorState), findsNothing);
      final retry = find.text('搜索刷新失败，重试');
      expect(retry.hitTestable(), findsOneWidget);
      expect(paginationRetry.hitTestable(), findsOneWidget);

      await tester.tap(retry);
      await tester.pump();
      expect(api.requests, [
        ('合成原关键词', 1),
        ('合成原关键词', 2),
        ('合成原关键词', 1),
        ('合成原关键词', 1),
      ]);
      expect(_shown(tester), [41, 42]);
      api.pending.last.complete(_page([43]));
      await tester.pumpAndSettle();
      expect(_shown(tester), [43]);
      expect(retry, findsNothing);
      expect(paginationRetry, findsNothing);

      await _submit(tester, '合成新关键词');
      expect(api.requests.last, ('合成新关键词', 1));
      expect(_shown(tester), isEmpty);
      api.pending.last.complete(_page([44]));
      await tester.pumpAndSettle();
      expect(_shown(tester), [44]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pagination failure keeps results and retries the same page without duplicate cards',
    (tester) async {
      final api = _SearchApi();
      await _mount(tester, api);
      await _submit(tester, '都市');
      api.pending.single.complete(
        _page(List.generate(8, (i) => i + 1), pages: 2),
      );
      await tester.pump();
      expect(find.text('已经到底了'), findsNothing);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1800));
      await tester.pump();
      expect(api.requests.last, ('都市', 2));
      api.pending.last.completeError(Exception('timeout'));
      await tester.pump();
      expect(find.byType(HgErrorState), findsNothing);
      expect(find.byType(HgVideoGridCard), findsWidgets);
      final retry = find.text('加载中断，点此重试');
      await tester.ensureVisible(retry);
      await tester.pump();
      await tester.tap(retry);
      await tester.pump();
      expect(api.requests, [('都市', 1), ('都市', 2), ('都市', 2)]);
      api.pending.last.complete(_page([8, 9], page: 2, pages: 2));
      await tester.pump();
      expect(find.text('加载中断，点此重试'), findsNothing);
      final shown = _shown(tester);
      expect(shown.where((id) => id == 8).length, 1);
      expect(shown, contains(9));
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(find.text('已经到底了'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a short first page automatically fetches the next page', (
    tester,
  ) async {
    final api = _SearchApi();
    await _mount(tester, api);
    await _submit(tester, '短列表');
    api.pending.single.complete(_page([1], pages: 2));
    await tester.pump();
    expect(api.requests, [('短列表', 1), ('短列表', 2)]);
    api.pending.last.complete(_page([2], page: 2, pages: 2));
    await tester.pump();
    expect(_shown(tester), [1, 2]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'duplicate cards and stale page metadata do not stall pagination',
    (tester) async {
      final api = _SearchApi();
      await _mount(tester, api);
      await _submit(tester, '重复列表');
      api.pending.single.complete(_page([1, 1], pages: 2));
      await tester.pump();
      expect(api.requests, [('重复列表', 1), ('重复列表', 2)]);
      expect(_shown(tester), [1]);

      api.pending.last.complete(_page([1, 2, 2], pages: 2));
      await tester.pump();
      expect(_shown(tester), [1, 2]);
      expect(api.requests, [('重复列表', 1), ('重复列表', 2)]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'empty search waits for the last page and exposes pagination retry',
    (tester) async {
      final api = _SearchApi();
      await _mount(tester, api);

      await _submit(tester, '空白页');
      api.pending.single.complete(_page([], pages: 2));
      await tester.pump();
      expect(api.requests, [('空白页', 1), ('空白页', 2)]);
      await tester.pump();
      expect(find.text('没有找到相关内容'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      api.pending.last.completeError(Exception('temporary failure'));
      await tester.pump();
      expect(find.text('没有找到相关内容'), findsNothing);
      await tester.tap(find.text('加载中断，点此重试'));
      await tester.pump();
      expect(api.requests, [('空白页', 1), ('空白页', 2), ('空白页', 2)]);

      api.pending.last.complete(_page([], page: 2, pages: 2));
      await tester.pumpAndSettle();
      expect(find.text('没有找到相关内容'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a late pagination response cannot append to a different query', (
    tester,
  ) async {
    final api = _SearchApi();
    await _mount(tester, api);
    await _submit(tester, '旧列表');
    api.pending.single.complete(
      _page(List.generate(8, (i) => i + 1), pages: 2),
    );
    await tester.pump();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1800));
    await tester.pump();
    final oldPage = api.pending.last;
    expect(api.requests.last, ('旧列表', 2));
    await _submit(tester, '新列表');
    api.pending.last.complete(_page([30]));
    await tester.pump();
    oldPage.complete(_page([9], page: 2, pages: 2));
    await tester.pump();
    expect(_shown(tester), [30]);
    expect(find.text('「新列表」的搜索结果'), findsOneWidget);
    expect(
      tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!
          .offset,
      0,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'recommendation opens detail with its matching neighboring feed',
    (tester) async {
      final api = _SearchApi();
      await _mount(tester, api);
      api.recommendations.complete(_page([11, 12, 13]));
      await tester.pump();
      final card = find.byType(HgVideoRailCard).at(1);
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      HgLocalHistory.resetQueueForTesting();
      await tester.tap(card);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final detail = tester.widget<DramaDetailPage>(
        find.byType(DramaDetailPage),
      );
      expect(detail.videoId, 12);
      expect(detail.feedIds, [11, 12, 13]);
      expect(detail.feedIndex, 1);
      expect(find.byType(HgLoading), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'keyboard search results show a foreground focus outline and open the selected result',
    (tester) async {
      final api = _SearchApi();
      await _mount(
        tester,
        api,
        viewport: const Size(920, 760),
        platform: TargetPlatform.windows,
      );
      await _submit(tester, '键盘搜剧');
      api.pending.single.complete(_page([41, 42]));
      await tester.pumpAndSettle();

      final cards = find.byType(HgVideoGridCard);
      expect(cards, findsNWidgets(2));
      final first = cards.at(0);
      final second = cards.at(1);
      final outline = find.byKey(const ValueKey('hg-grid-card-focus-outline'));
      Finder inCard(Finder card) =>
          find.descendant(of: card, matching: outline);
      bool isFocused(Finder card, String title) {
        final label = find.descendant(of: card, matching: find.text(title));
        return Focus.maybeOf(tester.element(label))?.hasPrimaryFocus == true;
      }

      expect(outline, findsNothing);
      for (var i = 0; i < 10 && !isFocused(first, '短剧41'); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      expect(isFocused(first, '短剧41'), isTrue);
      expect(
        inCard(first),
        findsOneWidget,
        reason: 'The focused result needs an outline above its opaque cover.',
      );
      expect(inCard(second), findsNothing);
      expect(tester.getRect(inCard(first)), tester.getRect(first));

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(isFocused(second, '短剧42'), isTrue);
      expect(inCard(first), findsNothing);
      expect(inCard(second), findsOneWidget);
      HgLocalHistory.resetQueueForTesting();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final detail = find.byType(DramaDetailPage);
      expect(tester.widget<DramaDetailPage>(detail).videoId, 42);
      Navigator.of(tester.element(detail)).pop();
      await tester.pumpAndSettle();
      expect(_shown(tester), [41, 42]);
      expect(api.requests, [('键盘搜剧', 1)]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'search bar stays visible and returning from detail restores scroll and results',
    (tester) async {
      final api = _SearchApi();
      await _mount(tester, api);
      await _submit(tester, '长列表');
      api.pending.single.complete(_page(List.generate(24, (i) => i + 1)));
      await tester.pump();
      final fieldTop = tester.getTopLeft(find.byType(TextField)).dy;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -650));
      await tester.pumpAndSettle();
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      final offset = scroll.offset;
      expect(offset, greaterThan(400));
      expect(tester.getTopLeft(find.byType(TextField)).dy, fieldTop);
      final card = find.byType(HgVideoGridCard).at(4);
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      final beforeDetail = scroll.offset;
      HgLocalHistory.resetQueueForTesting();
      await tester.tap(card);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final detail = tester.widget<DramaDetailPage>(
        find.byType(DramaDetailPage),
      );
      expect(detail.feedIds.length, 24);
      expect(find.byType(HgLoading), findsNothing);
      Navigator.of(tester.element(find.byType(DramaDetailPage))).pop();
      await tester.pumpAndSettle();
      expect(scroll.offset, beforeDetail);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '长列表',
      );
      expect(api.requests, [('长列表', 1)]);
      await tester.enterText(find.byType(TextField), '下一个');
      await tester.pump();
      expect(scroll.offset, 0);
      await tester.pump(const Duration(milliseconds: 300));
      api.suggestions['下一个']!.complete(['下一个联想']);
      await tester.pump();
      await tester.pump();
      expect(find.text('下一个联想'), findsOneWidget);
      expect(tester.getTopLeft(find.text('下一个联想')).dy, lessThan(160));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('hot words appear without waiting for recommendations', (
    tester,
  ) async {
    final api = _SearchApi();
    await _mount(tester, api);
    expect(find.text('大家都在搜'), findsOneWidget);
    expect(find.text('都市'), findsOneWidget);
    expect(api.recommendations.isCompleted, isFalse);
    expect(find.byType(HgLoading), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 1.6, 2.0]) {
    testWidgets('recommendation rail supports text scale $scale', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildHgTheme(Brightness.light),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Builder(
              builder: (context) => Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    height: HgVideoRailCard.heightFor(context, width: 134),
                    child: HgVideoRailCard(
                      video: const HgVideoCard(id: 1, title: '短剧标题', cover: ''),
                      onTap: () {},
                      width: 134,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('短剧标题'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'grid cards show episode information once and omit empty heat counts',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 180,
              height: 280,
              child: HgVideoGridCard(
                video: const HgVideoCard(
                  id: 1,
                  title: '短剧',
                  cover: '',
                  episodeCount: 12,
                ),
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('更新至 12 集'), findsOneWidget);
      expect(find.text('0'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
