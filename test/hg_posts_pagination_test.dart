import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/posts_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:provider/provider.dart';

HgPost _post(int id) => HgPost(id: id, title: '社区合成文章 $id', cover: '');

HgPage<HgPost> _page(int number, List<int> ids, {int pages = 2}) => HgPage(
  items: ids.map(_post).toList(growable: false),
  pagination: HgPagination(page: number, pages: pages, size: 24, total: 19),
);

class _Api extends HgApi {
  _Api() : super(baseUrl: 'https://example.test');

  final pages = <int>[];
  final nextPage = Completer<HgPage<HgPost>>();

  @override
  Future<HgPage<HgPost>> posts({int page = 1, int size = 20}) async {
    pages.add(page);
    if (page == 1) {
      return pages.length == 1
          ? _page(1, List.generate(18, (i) => i + 1))
          : _page(1, [41, 42, 43], pages: 1);
    }
    if (pages.where((attempt) => attempt == 2).length == 1) {
      return nextPage.future;
    }
    return _page(2, [18, 19]);
  }

  @override
  Future<HgPage<HgPost>> postsByCategory(
    String route, {
    int page = 1,
    int size = 20,
  }) async => _page(1, [51], pages: 1);

  @override
  Future<HgPage<HgPost>> postsByTag(
    String tag, {
    int page = 1,
    int size = 20,
  }) async => _page(1, [71], pages: 1);

  @override
  Future<HgPostDetail> post(int id) async =>
      HgPostDetail(post: _post(id), content: '<p>合成正文</p>');
}

Future<ScrollController> _showFeed(WidgetTester tester, _Api api) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    Provider<HgApi>.value(
      value: api,
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: const PostsPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final list = find.byKey(const PageStorageKey<String>('posts-0'));
  return tester.widget<CustomScrollView>(list).controller!;
}

void main() {
  testWidgets('returning to a community tab retains later pages and position', (
    tester,
  ) async {
    final api = _Api();
    final scroll = await _showFeed(tester, api);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(api.pages, [1, 2]);
    api.nextPage.complete(_page(2, [18, 19]));
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('社区合成文章 19').hitTestable(), findsWidgets);
    final offset = scroll.position.pixels;
    expect(offset, greaterThan(0));

    await tester.tap(find.text('短剧剧评'));
    await tester.pumpAndSettle();
    expect(find.text('社区合成文章 71').hitTestable(), findsWidgets);
    expect(find.text('社区合成文章 19').hitTestable(), findsNothing);

    await tester.tap(find.text('推荐'));
    await tester.pumpAndSettle();
    expect(api.pages, [1, 2]);
    expect(find.text('社区合成文章 19').hitTestable(), findsWidgets);
    final feed = find.byKey(const PageStorageKey<String>('posts-0'));
    final visible = tester.widget<CustomScrollView>(feed).controller!;
    expect(visible.position.pixels, closeTo(offset, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('community keeps browsable articles when load more fails', (
    tester,
  ) async {
    final api = _Api();
    final scroll = await _showFeed(tester, api);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(api.pages, [1, 2]);
    expect(find.text('社区合成文章 18').hitTestable(), findsWidgets);

    api.nextPage.completeError(const HgApiException('模拟社区接口超时'));
    await tester.pumpAndSettle();
    expect(find.text('社区合成文章 18').hitTestable(), findsWidgets);
    expect(find.byType(HgErrorState), findsNothing);
    expect(api.pages, [1, 2]);

    final retry = find.text('后续文章加载失败，重试');
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(api.pages, [1, 2]);
    expect(retry.hitTestable(), findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(api.pages, [1, 2, 2]);

    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('社区合成文章 19').hitTestable(), findsWidgets);
    expect(find.text('社区合成文章 18').hitTestable(), findsWidgets);
    expect(retry, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh ignores outstanding older community page', (
    tester,
  ) async {
    final api = _Api();
    final scroll = await _showFeed(tester, api);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(api.pages, [1, 2]);

    scroll.jumpTo(0);
    await tester.pump();
    await tester.drag(
      find.byKey(const PageStorageKey<String>('posts-0')),
      const Offset(0, 370),
    );
    await tester.pumpAndSettle();
    expect(api.pages, [1, 2, 1]);
    expect(find.text('社区合成文章 41').hitTestable(), findsWidgets);

    api.nextPage.complete(_page(2, [91]));
    await tester.pumpAndSettle();
    expect(find.text('社区合成文章 41').hitTestable(), findsWidgets);
    expect(find.text('社区合成文章 91'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
