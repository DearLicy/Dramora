import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/tags_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:provider/provider.dart';

class _TagsApi extends HgApi {
  _TagsApi({this.directoryFails = false, this.hotFails = false})
    : super(baseUrl: 'https://example.test');

  bool directoryFails;
  bool hotFails;
  final openedTags = <String>[];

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
