import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/topics_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:provider/provider.dart';

const _topicJson = {
  'id': 1,
  'title': '合成专题',
  'slug': 'topic-fixture',
  'video_count': 22,
};

class _Api extends HgApi {
  _Api() : super(baseUrl: 'https://example.test');

  final requests = <(String, int, int)>[];

  @override
  Future<HgPage<HgTopic>> topics({int page = 1, int size = 12}) async =>
      HgPage.fromJson({
        'items': [_topicJson],
      }, HgTopic.fromJson);

  @override
  Future<HgTopicDetail> topic(
    String slug, {
    int page = 1,
    int size = 20,
  }) async {
    requests.add((slug, page, size));
    // Use the real model decoder: the list it returns is fixed-length.
    final ids = page == 1 ? List.generate(20, (i) => i + 1) : [20, 21, 21, 22];
    return HgTopicDetail.fromJson({
      'topic': _topicJson,
      'videos': {
        'items': [
          for (final id in ids) {'id': id, 'title': '合成作品 $id'},
        ],
        'pagination': {'page': page, 'pages': 2, 'size': size, 'total': 22},
      },
    });
  }
}

Finder _card(int id) =>
    find.byWidgetPredicate((w) => w is HgVideoGridCard && w.video.id == id);

void main() {
  testWidgets('topic pagination appends works from decoded API pages', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _Api();
    await tester.pumpWidget(
      Provider<HgApi>.value(
        value: api,
        child: MaterialApp(
          theme: buildHgTheme(Brightness.light),
          home: const TopicsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The empty cover duplicates the visible label; use the actual featured
    // entry's title at the bottom of its card.
    await tester.tap(find.text('合成专题').last);
    await tester.pumpAndSettle();
    final detail = find.byType(TopicDetailPage);
    expect(detail, findsOneWidget);
    expect(_card(1), findsOneWidget);
    expect(api.requests, [('topic-fixture', 1, 20)]);

    final feed = find.descendant(
      of: detail,
      matching: find.byType(CustomScrollView),
    );
    for (var i = 0; i < 8 && _card(22).hitTestable().evaluate().isEmpty; i++) {
      await tester.drag(feed, const Offset(0, -650));
      await tester.pumpAndSettle();
    }

    expect(api.requests, contains(('topic-fixture', 2, 20)));
    expect(_card(22).hitTestable(), findsOneWidget);
    expect(_card(21), findsOneWidget);
    expect(_card(20), findsOneWidget);
    expect(api.requests, [('topic-fixture', 1, 20), ('topic-fixture', 2, 20)]);
    expect(tester.takeException(), isNull);
  });
}
