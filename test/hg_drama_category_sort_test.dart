import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/drama_category_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:provider/provider.dart';

const _category = HgVideoCategory(
  id: 1,
  name: '分类测试',
  route: 'ai-duanju',
  displayName: '分类测试',
  intro: '选择排序方式浏览',
);

class _CategoryApi extends HgApi {
  _CategoryApi(this.respond) : super(baseUrl: 'https://example.test');

  final Future<HgPage<HgVideoCard>> Function(String sort, int page) respond;
  final requests = <(String, int)>[];

  @override
  Future<HgPage<HgVideoCard>> category(
    String category, {
    int page = 1,
    int size = 20,
    String sort = '',
  }) {
    requests.add((sort, page));
    return respond(sort, page);
  }
}

HgPage<HgVideoCard> _page(
  List<HgVideoCard> items, {
  int number = 1,
  int pages = 1,
}) => HgPage(
  items: items,
  pagination: HgPagination(page: number, pages: pages, total: items.length),
);

const _popular = HgVideoCard(id: 99, title: '最热片单作品', cover: '');
const _late = HgVideoCard(id: 88, title: '旧排序迟到作品', cover: '');

Future<void> _openCategory(WidgetTester tester, _CategoryApi api) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    Provider<HgApi>.value(
      value: api,
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: const DramaCategoryPage(category: _category),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  for (final fails in [false, true]) {
    testWidgets(
      'sort switch ignores a late first-page ${fails ? 'error' : 'result'}',
      (tester) async {
        final old = Completer<HgPage<HgVideoCard>>();
        final api = _CategoryApi(
          (sort, _) async =>
              sort == 'popular' ? _page([_popular]) : await old.future,
        );
        await _openCategory(tester, api);
        await tester.tap(find.text('当前最热'));
        await tester.pumpAndSettle();
        expect(find.text('最热片单作品'), findsWidgets);

        if (fails) {
          old.completeError(Exception('旧排序失败'));
        } else {
          old.complete(_page([_late]));
        }
        await tester.pumpAndSettle();
        expect(find.text('最热片单作品'), findsWidgets);
        expect(find.text('旧排序迟到作品'), findsNothing);
        expect(find.text('内容没有加载出来'), findsNothing);
      },
    );
  }

  testWidgets('sort switch ignores pagination from the previous order', (
    tester,
  ) async {
    final oldNext = Completer<HgPage<HgVideoCard>>();
    final firstItems = List.generate(
      12,
      (index) => HgVideoCard(id: index + 1, title: '最新作品 $index', cover: ''),
    );
    final api = _CategoryApi((sort, page) async {
      if (sort == 'popular') return _page([_popular]);
      return page == 1 ? _page(firstItems, pages: 2) : await oldNext.future;
    });
    await _openCategory(tester, api);
    await tester.pumpAndSettle();
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(api.requests, [('new', 1), ('new', 2)]);
    scroll.jumpTo(0);
    await tester.pump();
    await tester.tap(find.text('当前最热'));
    await tester.pump();
    expect(find.text('最热片单作品'), findsWidgets);

    oldNext.complete(_page([_late], number: 2, pages: 2));
    await tester.pumpAndSettle();
    expect(api.requests, [('new', 1), ('new', 2), ('popular', 1)]);
    expect(find.text('1 部'), findsOneWidget);
    expect(find.text('最热片单作品'), findsWidgets);
    expect(find.text('旧排序迟到作品'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
