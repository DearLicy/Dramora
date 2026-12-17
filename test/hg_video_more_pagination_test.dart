import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/video_more_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:provider/provider.dart';

class _MoreApi extends HgApi {
  _MoreApi({this.failFirst = false, this.holdNext})
    : super(baseUrl: 'https://example.test');

  final Completer<void>? holdNext;

  final calls = <int>[];
  bool failFirst;
  bool failNext = true;

  @override
  Future<HgPage<HgVideoCard>> homeRecommendationsPage({
    int page = 1,
    int size = 20,
  }) => _read(page);

  @override
  Future<HgPage<HgVideoCard>> feed({
    int page = 1,
    int size = 20,
    String sort = '',
  }) => _read(page);

  Future<HgPage<HgVideoCard>> _read(int page) async {
    calls.add(page);
    if (page == 2) await holdNext?.future;
    if (page == 1 && failFirst) {
      failFirst = false;
      throw Exception('首页暂时不可用');
    }
    if (page == 2 && failNext) {
      throw Exception('下一页暂时不可用');
    }
    return HgPage(
      items: page == 1
          ? List.generate(
              12,
              (index) => HgVideoCard(
                id: index + 1,
                title: '已经浏览的作品 ${index + 1}',
                cover: '',
              ),
            )
          : const [HgVideoCard(id: 13, title: '重试加载的作品', cover: '')],
      pagination: HgPagination(page: page, pages: 2, total: 13),
    );
  }
}

Future<void> _openList(
  WidgetTester tester,
  _MoreApi api,
  HgVideoMoreKind kind,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    Provider<HgApi>.value(
      value: api,
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: VideoMorePage(kind: kind, title: '更多作品', subtitle: '继续浏览'),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _card(int id) =>
    find.byWidgetPredicate((w) => w is HgVideoGridCard && w.video.id == id);

void main() {
  for (final kind in HgVideoMoreKind.values) {
    testWidgets('$kind retains its list and only retries the failed page', (
      tester,
    ) async {
      final api = _MoreApi();
      await _openList(tester, api, kind);
      expect(_card(1), findsOneWidget);

      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();

      expect(_card(12), findsOneWidget);
      expect(api.calls, [1, 2]);
      expect(find.text('内容没有加载出来'), findsNothing);
      final retry = find.text('下一页加载失败，重试');
      expect(retry, findsOneWidget);

      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(_card(1), findsOneWidget);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(api.calls, [1, 2]);

      api.failNext = false;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(api.calls, [1, 2, 2]);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(_card(13), findsOneWidget);
      expect(find.text('已经到底了'), findsOneWidget);
      expect(retry, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('refresh can replace a pending pagination request', (
    tester,
  ) async {
    final holdNext = Completer<void>();
    final api = _MoreApi(holdNext: holdNext);
    await _openList(tester, api, HgVideoMoreKind.recommend);
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(api.calls, [1, 2]);

    scroll.jumpTo(0);
    await tester.pump();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 330));
    await tester.pumpAndSettle();
    expect(api.calls, [1, 2, 1]);
    expect(_card(1), findsOneWidget);

    holdNext.complete();
    await tester.pumpAndSettle();
    expect(_card(1), findsOneWidget);
    expect(find.text('内容没有加载出来'), findsNothing);
    expect(find.text('下一页加载失败，重试'), findsNothing);
  });

  testWidgets('an initial error still retries the first page', (tester) async {
    final api = _MoreApi(failFirst: true);
    await _openList(tester, api, HgVideoMoreKind.recommend);
    expect(find.text('内容没有加载出来'), findsOneWidget);
    await tester.tap(find.text('重新加载'));
    await tester.pumpAndSettle();
    expect(api.calls, [1, 1]);
    expect(_card(1), findsOneWidget);
  });
}
