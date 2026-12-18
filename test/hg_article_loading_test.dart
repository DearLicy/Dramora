import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/posts_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:provider/provider.dart';

const _post = HgPost(id: 24, title: '合成社区文章', cover: '');
const _previous = HgPost(id: 23, title: '上一篇合成文章', cover: '');
const _related = HgPost(id: 25, title: '相关合成文章', cover: '');
const _paragraph = '正文已经加载，应当立即可读。';
const _relatedPage = HgPage(
  items: [_related],
  pagination: HgPagination(page: 1, pages: 1, size: 12, total: 1),
);

class _ArticleApi extends HgApi {
  _ArticleApi({this.hasVideo = false}) : super(baseUrl: 'https://example.test');

  final bool hasVideo;
  final adjacent = Completer<HgPostAdjacent>();
  final related = Completer<HgPage<HgPost>>();
  final playbackResponse = Completer<HgPostPlayback>();
  final calls = <String>[];

  @override
  Future<HgPostDetail> post(int id) async {
    calls.add('post:$id');
    return HgPostDetail(
      post: _post,
      content: '<p>$_paragraph</p>${hasVideo ? '<video></video>' : ''}',
    );
  }

  @override
  Future<HgPostAdjacent> postAdjacent(int id) {
    calls.add('adjacent:$id');
    return adjacent.future;
  }

  @override
  Future<HgPage<HgPost>> postRelated(int id, {int page = 1, int size = 12}) {
    calls.add('related:$id');
    return related.future;
  }

  @override
  Future<HgPostPlayback> postPlayback(int id) {
    calls.add('playback:$id');
    return playbackResponse.future;
  }
}

Future<void> _openArticle(WidgetTester tester, _ArticleApi api) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    Provider<HgApi>.value(
      value: api,
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: const PostDetailPage(postId: 24),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('body and related posts do not wait for failed adjacent links', (
    tester,
  ) async {
    final api = _ArticleApi();
    await _openArticle(tester, api);
    expect(find.text(_paragraph), findsOneWidget);
    expect(api.calls, ['post:24', 'adjacent:24', 'related:24']);

    api.related.complete(_relatedPage);
    await tester.pumpAndSettle();
    expect(find.text(_related.title), findsOneWidget);
    expect(api.adjacent.isCompleted, isFalse);

    api.adjacent.completeError(const HgApiException('模拟上一篇接口离线'));
    await tester.pumpAndSettle();
    expect(find.text(_paragraph), findsOneWidget);
    expect(find.text(_related.title), findsOneWidget);
    expect(find.byType(HgErrorState), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('video resolution and related failures do not hide the article', (
    tester,
  ) async {
    final api = _ArticleApi(hasVideo: true);
    await _openArticle(tester, api);
    expect(find.text(_paragraph), findsOneWidget);
    expect(find.text('正在获取视频地址…'), findsOneWidget);
    expect(api.calls, contains('playback:24'));

    api.adjacent.complete(const HgPostAdjacent(previous: _previous));
    api.related.completeError(const HgApiException('模拟相关阅读接口离线'));
    await tester.pumpAndSettle();
    expect(find.text(_previous.title), findsOneWidget);
    expect(find.text(_paragraph), findsOneWidget);
    expect(api.playbackResponse.isCompleted, isFalse);

    api.playbackResponse.completeError(const HgApiException('模拟视频接口离线'));
    await tester.pumpAndSettle();
    expect(find.text('视频暂不可用'), findsOneWidget);
    expect(find.text(_paragraph), findsOneWidget);
    expect(find.byType(HgErrorState), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
