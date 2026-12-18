import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/posts_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:provider/provider.dart';

const _article = HgPost(
  id: 31,
  title: '测试文章标题',
  cover: '',
  createdAt: '2026-01-01',
  tags: ['测试题材'],
);
const _previous = HgPost(id: 30, title: '上一篇文章标题', cover: '');
const _related = HgPost(id: 32, title: '相关文章标题', cover: '');

class _ArticleApi extends HgApi {
  _ArticleApi() : super(baseUrl: 'https://example.test');

  @override
  Future<HgPostDetail> post(int id) async => const HgPostDetail(
    post: _article,
    content: '<h2>测试章节标题</h2><p>测试文章的正文段落。</p>',
  );

  @override
  Future<HgPostAdjacent> postAdjacent(int id) async =>
      const HgPostAdjacent(previous: _previous);

  @override
  Future<HgPage<HgPost>> postRelated(
    int id, {
    int page = 1,
    int size = 12,
  }) async => const HgPage(
    items: [_related],
    pagination: HgPagination(page: 1, pages: 1, size: 12, total: 1),
  );
}

double _contrast(Color foreground, Color background) {
  final a = Color.alphaBlend(foreground, background).computeLuminance();
  final b = background.computeLuminance();
  return a > b ? (a + 0.05) / (b + 0.05) : (b + 0.05) / (a + 0.05);
}

void main() {
  for (final brightness in [Brightness.dark, Brightness.light]) {
    testWidgets('community articles retain readable text in $brightness', (
      tester,
    ) async {
      final theme = buildHgTheme(brightness);
      await tester.pumpWidget(
        Provider<HgApi>.value(
          value: _ArticleApi(),
          child: MaterialApp(
            theme: theme,
            home: const PostDetailPage(postId: 31),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      final palette = Theme.of(
        tester.element(find.byType(Scaffold)),
      ).colorScheme;
      final background = scaffold.backgroundColor ?? palette.surface;

      void expectReadable(String text, Color backdrop) {
        final element = find.text(text);
        expect(element, findsOneWidget);
        final widget = tester.widget<Text>(element);
        final inherited = DefaultTextStyle.of(tester.element(element)).style;
        final foreground = inherited.merge(widget.style).color!;
        expect(
          _contrast(foreground, backdrop),
          greaterThanOrEqualTo(4.5),
          reason: '$text must remain readable in $brightness',
        );
      }

      for (final text in [
        _article.title,
        '测试章节标题',
        '测试文章的正文段落。',
        '2026-01-01',
        '继续阅读',
        '相关阅读',
        _related.title,
      ]) {
        expectReadable(text, background);
      }
      expectReadable('#测试题材', palette.surfaceContainer);
      final adjacentButton = tester.widget<TextButton>(
        find.ancestor(
          of: find.text(_previous.title),
          matching: find.byType(TextButton),
        ),
      );
      final adjacentBackground = adjacentButton.style!.backgroundColor!.resolve(
        {},
      )!;
      expectReadable(_previous.title, adjacentBackground);
      expectReadable('上一篇', adjacentBackground);
      expect(tester.takeException(), isNull);
    });
  }
}
