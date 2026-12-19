import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/tag_feed_page.dart';
import 'package:guomu/hg/pages/tags_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:provider/provider.dart';

class _TagsApi extends HgApi {
  _TagsApi({
    this.directoryFails = false,
    this.hotFails = false,
    this.feedPage,
  })
    : super(baseUrl: 'https://example.test');

  bool directoryFails;
  bool hotFails;
  final Future<HgPage<HgVideoCard>> Function(int page)? feedPage;
  final openedTags = <String>[];
  final requestedTagPages = <int>[];

  @override
  Future<HgTagDirectory> tagDirectory() async {
    if (directoryFails) throw StateError('directory unavailable');
    return const HgTagDirectory(
      groups: [
        HgTagGroup(
          id: 1,
          code: 'modern',
          name: '现代题材',
          tags: [
            HgTag(
              id: 2,
              name: '都市故事',
              slug: 'city',
              categoryId: 1,
              categoryName: '现代题材',
            ),
          ],
        ),
      ],
    );
  }

  @override
  Future<List<String>> hotSearchTags() async {
    if (hotFails) throw StateError('hot tags unavailable');
    return const ['热门故事'];
  }

  @override
  Future<HgPage<HgVideoCard>> videosByTag(
    String tag, {
    int page = 1,
    int size = 20,
  }) async {
    openedTags.add(tag);
    requestedTagPages.add(page);
    final respond = feedPage;
    if (respond != null) return respond(page);
    return const HgPage<HgVideoCard>(
      items: [],
      pagination: HgPagination(page: 1, pages: 1, size: 24, total: 0),
    );
  }
}

Future<void> _openTagDirectory(WidgetTester tester, _TagsApi api) async {
  tester.view.physicalSize = const Size(390, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    Provider<HgApi>.value(
      value: api,
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(
                context,
              ).push(MaterialPageRoute<void>(builder: (_) => const TagsPage())),
              child: const Text('打开标签'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开标签'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('keyboard can choose a tag category and open its feed', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final api = _TagsApi();
      await _openTagDirectory(tester, api);

      Future<void> focusLabel(Finder target, String label) async {
        expect(target, findsOneWidget);
        for (var i = 0; i < 8; i++) {
          if (Focus.maybeOf(tester.element(target))?.hasPrimaryFocus == true) {
            return;
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
        }
        expect(
          Focus.maybeOf(tester.element(target))?.hasPrimaryFocus,
          isTrue,
          reason: 'Tab must reach $label in the tag directory',
        );
      }

      final modern = find.text('现代题材');
      await focusLabel(modern, '现代题材');
      SemanticsData categoryState(String label) =>
          find.semantics.byLabel(label).evaluate().single.getSemanticsData();

      var modernState = categoryState('现代题材');
      expect(modernState.flagsCollection.isButton, isTrue);
      expect(modernState.flagsCollection.isSelected, isFalse);
      expect(modernState.hasAction(SemanticsAction.tap), isTrue);
      expect(categoryState('热门').flagsCollection.isSelected, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      modernState = find.semantics
          .byLabel('现代题材')
          .evaluate()
          .map((node) => node.getSemanticsData())
          .singleWhere((data) => data.hasAction(SemanticsAction.tap));
      expect(modernState.flagsCollection.isSelected, isTrue);
      expect(categoryState('热门').flagsCollection.isSelected, isFalse);

      await focusLabel(find.text('都市故事'), '都市故事');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(TagFeedPage), findsOneWidget);
      expect(api.openedTags, ['都市故事']);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('category tags still open when the hot-tags request fails', (
    tester,
  ) async {
    final api = _TagsApi(hotFails: true);
    await _openTagDirectory(tester, api);

    expect(find.text('都市故事'), findsOneWidget);
    expect(find.text('热门标签暂时无法更新'), findsOneWidget);
    expect(find.text('内容没有加载出来'), findsNothing);

    await tester.tap(find.text('都市故事'));
    await tester.pumpAndSettle();
    expect(api.openedTags, ['都市故事']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('short tag feeds can load the next page without scrolling', (
    tester,
  ) async {
    final next = Completer<HgPage<HgVideoCard>>();
    final api = _TagsApi(
      feedPage: (page) async {
        if (page == 1) {
          return const HgPage<HgVideoCard>(
            items: [HgVideoCard(id: 41, title: '第一页短剧', cover: '')],
            pagination: HgPagination(page: 1, pages: 2),
          );
        }
        return next.future;
      },
    );
    List<int> shownIds() => tester
        .widgetList<HgVideoGridCard>(find.byType(HgVideoGridCard))
        .map((card) => card.video.id)
        .toList();

    await _openTagDirectory(tester, api);
    await tester.tap(find.text('现代题材'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('都市故事'));
    await tester.pumpAndSettle();
    expect(find.byType(TagFeedPage), findsOneWidget);
    expect(shownIds(), [41]);
    expect(api.requestedTagPages, [1]);

    final more = find.text('加载更多');
    expect(more.hitTestable(), findsOneWidget);
    await tester.tap(more);
    await tester.pump();
    expect(api.requestedTagPages, [1, 2]);
    expect(shownIds(), [41]);
    expect(more, findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    next.complete(
      const HgPage<HgVideoCard>(
        items: [HgVideoCard(id: 42, title: '第二页短剧', cover: '')],
        pagination: HgPagination(page: 2, pages: 2),
      ),
    );
    await tester.pumpAndSettle();
    expect(shownIds(), [41, 42]);
    expect(api.requestedTagPages, [1, 2]);
    expect(more, findsNothing);
    expect(find.text('已经到底了'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh discards an older page of the same tag', (tester) async {
    final pending = Completer<HgPage<HgVideoCard>>();
    var laterRequests = 0;
    final api = _TagsApi(
      feedPage: (page) async {
        if (page == 1) {
          return HgPage<HgVideoCard>(
            items: [
              for (var id = 1; id <= 12; id++)
                HgVideoCard(id: id, title: '合成城市故事 $id', cover: ''),
            ],
            pagination: const HgPagination(page: 1, pages: 2),
          );
        }
        if (++laterRequests == 1) return pending.future;
        return const HgPage<HgVideoCard>(
          items: [HgVideoCard(id: 61, title: '当前第二页短剧', cover: '')],
          pagination: HgPagination(page: 2, pages: 2),
        );
      },
    );
    await _openTagDirectory(tester, api);
    await tester.tap(find.text('现代题材'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('都市故事'));
    await tester.pumpAndSettle();
    expect(find.byType(TagFeedPage), findsOneWidget);
    expect(api.requestedTagPages, [1]);

    final list = find.byType(CustomScrollView);
    final scroll = tester.widget<CustomScrollView>(list).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(api.requestedTagPages, [1, 2]);

    scroll.jumpTo(0);
    await tester.pump();
    await tester.drag(list, const Offset(0, 360));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(api.requestedTagPages, [1, 2, 1]);
    expect(pending.isCompleted, isFalse);

    pending.complete(
      const HgPage<HgVideoCard>(
        items: [HgVideoCard(id: 51, title: '过期第二页短剧', cover: '')],
        pagination: HgPagination(page: 2, pages: 2),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('12 部'), findsOneWidget);
    expect(api.requestedTagPages, [1, 2, 1]);

    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(api.requestedTagPages, [1, 2, 1, 2]);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('当前第二页短剧').hitTestable(), findsWidgets);
    expect(find.text('过期第二页短剧'), findsNothing);
    expect(find.text('已经到底了'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'hot tags survive directory failure and retry restores categories',
    (tester) async {
      final api = _TagsApi(directoryFails: true);
      await _openTagDirectory(tester, api);

      expect(find.text('热门故事'), findsOneWidget);
      expect(find.text('标签分类暂时无法更新'), findsOneWidget);
      api.directoryFails = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('标签分类暂时无法更新'), findsNothing);
      await tester.tap(find.text('现代题材'));
      await tester.pumpAndSettle();
      expect(find.text('都市故事'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('failed pull-to-refresh retains the selected category and tags', (
    tester,
  ) async {
    final api = _TagsApi();
    await _openTagDirectory(tester, api);
    await tester.tap(find.text('现代题材'));
    await tester.pumpAndSettle();
    expect(find.text('都市故事'), findsOneWidget);

    api.directoryFails = true;
    api.hotFails = true;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 360));
    await tester.pumpAndSettle();
    expect(find.text('标签暂时无法更新，已保留上次内容'), findsOneWidget);
    expect(find.text('都市故事'), findsOneWidget);
    await tester.tap(find.text('热门'));
    await tester.pumpAndSettle();
    expect(find.text('热门故事'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('two failed requests show the full retry when no data exists', (
    tester,
  ) async {
    final api = _TagsApi(directoryFails: true, hotFails: true);
    await _openTagDirectory(tester, api);

    expect(find.text('内容没有加载出来'), findsOneWidget);
    api.hotFails = false;
    await tester.tap(find.text('重新加载'));
    await tester.pumpAndSettle();
    expect(find.text('热门故事'), findsOneWidget);
    expect(find.text('内容没有加载出来'), findsNothing);
  });
}
