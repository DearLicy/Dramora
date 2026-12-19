import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/user_activity_pages.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

HgPage<HgAuthor> _page(int number, Iterable<int> ids, {int pages = 2}) =>
    HgPage.fromJson({
      'items': [
        for (final id in ids) {'id': id, 'nickname': '合成创作者 $id'},
      ],
      'pagination': {'page': number, 'pages': pages, 'size': 50, 'total': 51},
    }, HgAuthor.fromJson);

class _FollowsApi extends HgApi {
  _FollowsApi() : super(baseUrl: 'https://example.test');

  final requests = <(int, int)>[];
  final nextPage = Completer<HgPage<HgAuthor>>();
  Completer<HgPage<HgAuthor>>? nextRefresh;

  @override
  Future<HgPage<HgAuthor>> myFollows({int page = 1, int size = 30}) async {
    requests.add((page, size));
    if (page == 1) {
      final pending = nextRefresh;
      nextRefresh = null;
      if (pending != null) return pending.future;
      return requests.length == 1
          ? _page(1, List.generate(50, (i) => i + 1))
          : _page(1, [60, 61], pages: 1);
    }
    if (requests.where((call) => call.$1 == 2).length == 1) {
      return nextPage.future;
    }
    return _page(2, [50, 51, 51]);
  }
}

class _MutableFollowsApi extends HgApi {
  _MutableFollowsApi() : super(baseUrl: 'https://example.test');

  final ids = List.generate(52, (i) => i + 1);
  final requests = <(int, int)>[];

  @override
  Future<HgPage<HgAuthor>> myFollows({int page = 1, int size = 30}) async {
    requests.add((page, size));
    return _page(page, ids.skip((page - 1) * size).take(size));
  }

  @override
  Future<void> follow(int userId, bool on) async {
    if (!on) ids.remove(userId);
  }
}

Future<ScrollPosition> _showFollows(WidgetTester tester, HgApi api) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({
    'guomu.hg.token': 'synthetic-follows-fixture',
  });
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<HgApi>.value(value: api),
        ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
      ],
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: const MyFollowsPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final list = find.byType(ListView);
  return tester
      .state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)),
      )
      .position;
}

void main() {
  testWidgets(
    'unfollowing does not skip the author shifted across the boundary',
    (tester) async {
      final api = _MutableFollowsApi();
      final scroll = await _showFollows(tester, api);
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      final author = find.text('合成创作者 50');
      final row = find.ancestor(of: author, matching: find.byType(Row)).first;
      final remove = find.descendant(of: row, matching: find.text('取消关注'));
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('合成创作者 50'), findsNothing);
      await tester.tap(find.text('加载更多关注'));
      await tester.pumpAndSettle();
      expect(api.requests, [(1, 50), (1, 50), (2, 50)]);

      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('合成创作者 51').hitTestable(), findsOneWidget);
      expect(find.text('合成创作者 52').hitTestable(), findsOneWidget);
      expect(find.text('合成创作者 50'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('following beyond fifty loads more and retries the same page', (
    tester,
  ) async {
    final api = _FollowsApi();
    final scroll = await _showFollows(tester, api);
    expect(api.requests, [(1, 50)]);
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('合成创作者 50').hitTestable(), findsOneWidget);
    final loadMore = find.text('加载更多关注');
    expect(loadMore.hitTestable(), findsOneWidget);
    await tester.tap(loadMore);
    await tester.pump();
    expect(api.requests, [(1, 50), (2, 50)]);

    api.nextPage.completeError(const HgApiException('模拟关注名单暂不可用'));
    await tester.pumpAndSettle();
    expect(find.text('合成创作者 50').hitTestable(), findsOneWidget);
    final retry = find.text('加载更多失败，重试');
    expect(retry.hitTestable(), findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(api.requests, [(1, 50), (2, 50), (2, 50)]);
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('合成创作者 50').hitTestable(), findsOneWidget);
    expect(find.text('合成创作者 51').hitTestable(), findsOneWidget);
    expect(loadMore, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed follows refresh keeps every loaded page and can retry', (
    tester,
  ) async {
    final api = _FollowsApi();
    final scroll = await _showFollows(tester, api);
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.text('加载更多关注'));
    await tester.pump();
    expect(api.requests, [(1, 50), (2, 50)]);
    api.nextPage.complete(_page(2, [50, 51]));
    await tester.pumpAndSettle();

    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    final pending = Completer<HgPage<HgAuthor>>();
    api.nextRefresh = pending;
    final first = find.text('合成创作者 1');
    await tester.drag(find.byType(ListView), const Offset(0, 360));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.requests, [(1, 50), (2, 50), (1, 50)]);
    expect(first, findsOneWidget);

    pending.completeError(
      const HgApiException('模拟关注刷新失败', statusCode: 503),
    );
    await tester.pumpAndSettle();
    final retry = find.text('刷新关注失败，重试');
    expect(first.hitTestable(), findsOneWidget);
    expect(retry.hitTestable(), findsOneWidget);
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('合成创作者 51').hitTestable(), findsOneWidget);

    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(api.requests, [(1, 50), (2, 50), (1, 50), (1, 50)]);
    expect(retry, findsNothing);
    expect(first, findsNothing);
    expect(find.text('合成创作者 60').hitTestable(), findsOneWidget);
    expect(find.text('合成创作者 51'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh replaces the list without appending a late older page', (
    tester,
  ) async {
    final api = _FollowsApi();
    final scroll = await _showFollows(tester, api);
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.text('加载更多关注'));
    await tester.pump();
    expect(api.requests, [(1, 50), (2, 50)]);

    scroll.jumpTo(0);
    await tester.pump();
    await tester.drag(find.byType(ListView), const Offset(0, 360));
    await tester.pumpAndSettle();
    expect(api.requests, [(1, 50), (2, 50), (1, 50)]);
    expect(find.text('合成创作者 60'), findsOneWidget);

    api.nextPage.complete(_page(2, [51]));
    await tester.pumpAndSettle();
    expect(find.text('合成创作者 60'), findsOneWidget);
    expect(find.text('合成创作者 51'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
