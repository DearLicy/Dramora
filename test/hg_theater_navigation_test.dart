import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/category_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:provider/provider.dart';

class _TheaterApi extends HgApi {
  _TheaterApi({this.initialFeed, this.emptyFeed = false})
    : super(baseUrl: 'https://example.test');

  final Completer<void>? initialFeed;
  final bool emptyFeed;

  final calls = <String>[];
  bool failFeed = false;
  bool failShorts = false;
  String shortListTitle = '短剧片单';

  @override
  Future<HgPage<HgVideoCard>> feed({
    int page = 1,
    int size = 20,
    String sort = '',
  }) async {
    calls.add('全部');
    await initialFeed?.future;
    if (failFeed) throw Exception('片单暂时不可用');
    return emptyFeed
        ? const HgPage(
            items: [],
            pagination: HgPagination(page: 1, pages: 1, total: 0),
          )
        : _page(1, '全部片单');
  }

  @override
  Future<HgPage<HgVideoCard>> category(
    String category, {
    int page = 1,
    int size = 20,
    String sort = '',
  }) async {
    calls.add(category);
    if (category != 'ai-duanju') return _page(3, '漫剧片单');
    if (failShorts) throw const HgApiException('合成短剧刷新失败', statusCode: 503);
    return _page(2, shortListTitle);
  }

  HgPage<HgVideoCard> _page(int id, String title) => HgPage(
    items: [HgVideoCard(id: id, title: title, cover: '')],
    pagination: const HgPagination(page: 1, pages: 1, total: 1),
  );
}

Future<void> _showTheater(
  WidgetTester tester,
  _TheaterApi api, {
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    Provider<HgApi>.value(
      value: api,
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: const Scaffold(body: CategoryPage()),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Finder _card(int id) =>
    find.byWidgetPredicate((w) => w is HgVideoGridCard && w.video.id == id);

Finder _tab(String label) => find.bySemanticsLabel(label);

void main() {
  testWidgets('theater shows a loading skeleton while its feed is delayed', (
    tester,
  ) async {
    final response = Completer<void>();
    final api = _TheaterApi(initialFeed: response);
    await _showTheater(tester, api, settle: false);
    expect(find.byType(HgLoading), findsOneWidget);
    expect(tester.takeException(), isNull);
    response.complete();
    await tester.pumpAndSettle();
    expect(_card(1), findsOneWidget);
  });

  testWidgets('a failed theater feed can retry without a layout error', (
    tester,
  ) async {
    final api = _TheaterApi()..failFeed = true;
    await _showTheater(tester, api);
    expect(find.text('重新加载'), findsOneWidget);
    expect(tester.takeException(), isNull);

    api.failFeed = false;
    await tester.tap(find.text('重新加载'));
    await tester.pumpAndSettle();
    expect(api.calls, ['全部', '全部']);
    expect(_card(1), findsOneWidget);
  });

  testWidgets(
    'a failed theater filter refresh keeps its cards and has scoped retry',
    (tester) async {
      final api = _TheaterApi();
      await _showTheater(tester, api);
      await tester.tap(find.text('短剧'));
      await tester.pumpAndSettle();
      expect(_card(2).hitTestable(), findsOneWidget);

      api.failShorts = true;
      await tester.drag(
        find.byKey(const PageStorageKey<String>('theater-1')),
        const Offset(0, 360),
      );
      await tester.pumpAndSettle();

      final retry = find.text('刷新失败，重试');
      expect(api.calls, ['全部', 'ai-duanju', 'ai-duanju']);
      expect(_card(2).hitTestable(), findsOneWidget);
      expect(retry.hitTestable(), findsOneWidget);

      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      expect(_card(1).hitTestable(), findsOneWidget);
      expect(retry.hitTestable(), findsNothing);
      await tester.tap(find.text('短剧'));
      await tester.pumpAndSettle();
      expect(_card(2).hitTestable(), findsOneWidget);
      expect(retry.hitTestable(), findsOneWidget);
      expect(api.calls, ['全部', 'ai-duanju', 'ai-duanju']);

      api.failShorts = false;
      api.shortListTitle = '恢复后的短剧片单';
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(api.calls, ['全部', 'ai-duanju', 'ai-duanju', 'ai-duanju']);
      expect(find.text('恢复后的短剧片单'), findsWidgets);
      expect(retry.hitTestable(), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('theater filters can be reached and activated by keyboard', (
    tester,
  ) async {
    final api = _TheaterApi(emptyFeed: true);
    await _showTheater(tester, api);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(api.calls, ['全部', 'ai-duanju']);
    expect(_card(2), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(api.calls, ['全部', 'ai-duanju', 'ai-manju']);
    expect(_card(3), findsOneWidget);
  });

  testWidgets(
    'theater announces each filter once and keeps selection on swipe',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final api = _TheaterApi();
        await _showTheater(tester, api);
        final all = _tab('全部');
        final shorts = _tab('短剧');
        final animation = _tab('漫剧');
        expect(all, findsOneWidget);
        expect(shorts, findsOneWidget);
        expect(animation, findsOneWidget);
        final shortsData = tester.getSemantics(shorts).getSemanticsData();
        expect(shortsData.flagsCollection.isButton, isTrue);
        expect(shortsData.flagsCollection.isFocusable, isTrue);
        expect(shortsData.hasAction(SemanticsAction.tap), isTrue);
        expect(
          tester
              .getSemantics(all)
              .getSemanticsData()
              .flagsCollection
              .isSelected,
          isTrue,
        );
        expect(shortsData.flagsCollection.isSelected, isFalse);

        await tester.drag(find.byType(PageView), const Offset(-310, 0));
        await tester.pumpAndSettle();
        expect(api.calls, ['全部', 'ai-duanju']);
        expect(_card(2), findsOneWidget);
        expect(
          tester
              .getSemantics(all)
              .getSemanticsData()
              .flagsCollection
              .isSelected,
          isFalse,
        );
        expect(
          tester
              .getSemantics(shorts)
              .getSemanticsData()
              .flagsCollection
              .isSelected,
          isTrue,
        );
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
}
