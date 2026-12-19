import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/login_sheet.dart';
import 'package:guomu/hg/pages/posts_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:guomu/hg/widgets/hg_pressable.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _post = HgPost(id: 24, title: '合成社区文章', cover: '');
const _previous = HgPost(id: 23, title: '上一篇合成文章', cover: '');
const _related = HgPost(id: 25, title: '相关合成文章', cover: '');
const _next = HgPost(id: 26, title: '之后的合成文章', cover: '');
const _paragraph = '正文已经加载，应当立即可读。';
const _lastParagraph = '这是正文末段，点击重试也不应该跳走。';
const _feedPage = HgPage(
  items: [_post],
  pagination: HgPagination(page: 1, pages: 1, size: 24, total: 1),
);
const _emptyPage = HgPage<HgPost>(
  items: [],
  pagination: HgPagination(page: 1, pages: 1, size: 12, total: 0),
);
const _relatedPage = HgPage(
  items: [_related],
  pagination: HgPagination(page: 1, pages: 1, size: 12, total: 1),
);

class _ArticleApi extends HgApi {
  _ArticleApi({this.hasVideo = false, this.longBody = false})
    : super(baseUrl: 'https://example.test');

  final bool hasVideo;
  final bool longBody;
  final adjacent = Completer<HgPostAdjacent>();
  final related = Completer<HgPage<HgPost>>();
  final relatedRetry = Completer<HgPage<HgPost>>();
  final playbackResponse = Completer<HgPostPlayback>();
  final calls = <String>[];

  @override
  Future<HgPage<HgPost>> posts({int page = 1, int size = 20}) async =>
      _feedPage;

  @override
  Future<HgPage<HgPost>> postsByCategory(
    String route, {
    int page = 1,
    int size = 20,
  }) async => _emptyPage;

  @override
  Future<HgPage<HgPost>> postsByTag(
    String tag, {
    int page = 1,
    int size = 20,
  }) async => _emptyPage;

  @override
  Future<HgPostDetail> post(int id) async {
    calls.add('post:$id');
    final extra = longBody && id == _post.id
        ? '<p>用来滚动的合成正文段落。</p>' * 19 + '<p>$_lastParagraph</p>'
        : '';
    return HgPostDetail(
      post: switch (id) {
        23 => _previous,
        25 => _related,
        26 => _next,
        _ => _post,
      },
      content: '<p>$_paragraph</p>$extra${hasVideo ? '<video></video>' : ''}',
    );
  }

  @override
  Future<HgPostAdjacent> postAdjacent(int id) {
    calls.add('adjacent:$id');
    return id == _post.id
        ? adjacent.future
        : Future.value(const HgPostAdjacent());
  }

  @override
  Future<HgPage<HgPost>> postRelated(int id, {int page = 1, int size = 12}) {
    calls.add('related:$id');
    if (id != _post.id) return Future.value(_emptyPage);
    return calls.where((call) => call == 'related:$id').length == 1
        ? related.future
        : relatedRetry.future;
  }

  @override
  Future<HgPostPlayback> postPlayback(int id) {
    calls.add('playback:$id');
    return playbackResponse.future;
  }
}

class _DelayedArticleCommentApi extends _ArticleApi {
  final sends = <({int postId, String text, Completer<void> reply})>[];
  final commentsRead = <int>[];

  @override
  Future<HgCommentPage> postComments(
    int id, {
    int page = 1,
    int size = 30,
  }) async {
    commentsRead.add(id);
    return const HgCommentPage(items: [], pagination: HgPagination());
  }

  @override
  Future<void> sendPostComment(int id, String text) {
    final reply = Completer<void>();
    sends.add((postId: id, text: text, reply: reply));
    return reply.future;
  }
}

class _ArticleLikeApi extends _ArticleApi {
  _ArticleLikeApi({this.liked = false, this.count = 7}) {
    adjacent.complete(const HgPostAdjacent());
    related.complete(_emptyPage);
  }

  final bool liked;
  final int count;
  final writes = <({int id, bool liked, Completer<void> reply})>[];

  @override
  Future<HgPostDetail> post(int id) async => HgPostDetail(
    post: _post,
    content: '<p>$_paragraph</p>',
    likeCount: count,
    isLiked: liked,
  );

  @override
  Future<void> likePost(int id, bool on) {
    final reply = Completer<void>();
    writes.add((id: id, liked: on, reply: reply));
    return reply.future;
  }
}

Finder _likeAction(bool liked) => find.ancestor(
  of: find.byIcon(
    liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
  ),
  matching: find.byType(HgInkWell),
);

void _expectLikes(bool liked, int count) {
  final action = _likeAction(liked);
  expect(action, findsOneWidget);
  expect(
    find.descendant(of: action, matching: find.text('$count')),
    findsOneWidget,
  );
}

Future<void> _openArticle(
  WidgetTester tester,
  _ArticleApi api, {
  bool viaFeed = false,
  AuthController? auth,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<HgApi>.value(value: api),
        if (auth != null) ChangeNotifierProvider.value(value: auth),
      ],
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: viaFeed ? const PostsPage() : const PostDetailPage(postId: 24),
      ),
    ),
  );
  if (viaFeed) {
    await tester.pumpAndSettle();
    await tester.tap(find.text(_post.title).hitTestable());
    await tester.pumpAndSettle();
  } else {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('dismissing a guest article like keeps the shown count', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final api = _ArticleLikeApi();
    final auth = AuthController(api, await SharedPreferences.getInstance());
    addTearDown(auth.dispose);
    await _openArticle(tester, api, viaFeed: true, auth: auth);
    _expectLikes(false, 7);

    await tester.tap(_likeAction(false));
    await tester.pumpAndSettle();
    expect(find.byType(LoginSheet), findsOneWidget);
    await tester.tapAt(const Offset(30, 100));
    await tester.pumpAndSettle();

    expect(find.byType(LoginSheet), findsNothing);
    expect(find.text(_paragraph), findsOneWidget);
    _expectLikes(false, 7);
    expect(api.writes, isEmpty);
    expect(tester.widget<HgInkWell>(_likeAction(false)).onTap, isNotNull);
    expect(tester.takeException(), isNull);
  });

  for (final liked in [false, true]) {
    final action = liked ? 'unlike' : 'like';
    testWidgets('article $action safely rolls back and retries', (
      tester,
    ) async {
      // A zero count from the server can coexist with the user's own like.
      final count = liked ? 0 : 7;
      final nextCount = liked ? 0 : 8;
      SharedPreferences.setMockInitialValues({'guomu.hg.token': 'test-token'});
      final api = _ArticleLikeApi(liked: liked, count: count);
      final auth = AuthController(api, await SharedPreferences.getInstance());
      addTearDown(auth.dispose);
      await _openArticle(tester, api, viaFeed: true, auth: auth);
      _expectLikes(liked, count);

      try {
        final expected = (_post.id, !liked);
        await tester.tap(_likeAction(liked));
        await tester.pumpAndSettle();
        expect(api.writes.map((item) => (item.id, item.liked)), [expected]);
        _expectLikes(!liked, nextCount);
        expect(tester.widget<HgInkWell>(_likeAction(!liked)).onTap, isNull);
        await tester.tapAt(tester.getCenter(_likeAction(!liked)));
        await tester.pump();
        expect(api.writes, hasLength(1));

        api.writes.single.reply.completeError(
          const HgApiException('合成文章点赞暂不可用'),
        );
        await tester.pumpAndSettle();
        _expectLikes(liked, count);
        expect(find.text('合成文章点赞暂不可用'), findsOneWidget);
        expect(tester.widget<HgInkWell>(_likeAction(liked)).onTap, isNotNull);

        await tester.tap(_likeAction(liked));
        await tester.pump();
        expect(api.writes.map((item) => (item.id, item.liked)), [
          expected,
          expected,
        ]);
        api.writes.last.reply.complete();
        await tester.pumpAndSettle();
        _expectLikes(!liked, nextCount);
        expect(tester.widget<HgInkWell>(_likeAction(!liked)).onTap, isNotNull);
        expect(tester.takeException(), isNull);
      } finally {
        for (final item in api.writes.where((item) => !item.reply.isCompleted)) {
          item.reply.complete();
        }
        await tester.pumpAndSettle();
      }
    });
  }

  testWidgets('sent article comment preserves the next draft and its focus', (
    tester,
  ) async {
    const user = HgUser(id: 33, username: 'reader', nickname: '合成评论读者');
    SharedPreferences.setMockInitialValues({
      'guomu.hg.token': 'test-token',
      'guomu.hg.user': jsonEncode(user.toJson()),
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _DelayedArticleCommentApi()
      ..adjacent.complete(const HgPostAdjacent())
      ..related.complete(_emptyPage);
    final auth = AuthController(api, prefs);
    addTearDown(auth.dispose);
    await _openArticle(tester, api, viaFeed: true, auth: auth);
    await tester.tap(find.text('说点什么…').hitTestable());
    await tester.pumpAndSettle();

    final editor = find.byType(TextField);
    final send = find.byIcon(Icons.arrow_upward_rounded).hitTestable();
    try {
      await tester.enterText(editor, ' 第一条文章评论 ');
      await tester.tap(send);
      await tester.pump();
      expect(api.sends.map((item) => (item.postId, item.text)), [
        (24, '第一条文章评论'),
      ]);

      await tester.enterText(editor, '下一条文章草稿');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      expect(api.sends, hasLength(1));
      await tester.showKeyboard(editor);

      api.sends.single.reply.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(editor).controller!.text, '下一条文章草稿');
      final input = tester.widget<EditableText>(find.byType(EditableText));
      expect(input.focusNode.hasFocus, isTrue);
      expect(api.commentsRead, [24, 24]);

      await tester.tap(send);
      await tester.pump();
      expect(api.sends.map((item) => (item.postId, item.text)), [
        (24, '第一条文章评论'),
        (24, '下一条文章草稿'),
      ]);
      api.sends.last.reply.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(editor).controller!.text, isEmpty);
      expect(api.commentsRead, [24, 24, 24]);
      expect(tester.takeException(), isNull);
    } finally {
      final unfinished = api.sends.where((item) => !item.reply.isCompleted);
      for (final item in unfinished) {
        item.reply.complete();
      }
      await tester.pumpAndSettle();
    }
  });

  for (final hasPrevious in [true, false]) {
    testWidgets(
      hasPrevious
          ? 'Tab and Enter open the next article without mistaking the previous one'
          : 'an article with only a next neighbor still announces it as next',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final api = _ArticleApi();
          await _openArticle(tester, api, viaFeed: true);
          api.adjacent.complete(
            HgPostAdjacent(
              previous: hasPrevious ? _previous : null,
              next: _next,
            ),
          );
          api.related.complete(_emptyPage);
          await tester.pumpAndSettle();
          expect(find.text(_paragraph), findsOneWidget);
          expect(find.text(_next.title).hitTestable(), findsOneWidget);

          final next = find.bySemanticsLabel('下一篇：之后的合成文章');
          final previous = find.bySemanticsLabel('上一篇：上一篇合成文章');
          var reachedNext = false;
          for (var i = 0; i < 16; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();
            if (next.evaluate().isNotEmpty &&
                tester
                    .getSemantics(next)
                    .getSemanticsData()
                    .flagsCollection
                    .isFocused) {
              reachedNext = true;
              break;
            }
          }
          expect(reachedNext, isTrue, reason: '文章里的下一篇必须有明确名称且可用 Tab 到达');
          expect(next, findsOneWidget);
          expect(previous, hasPrevious ? findsOneWidget : findsNothing);
          final button = tester.getSemantics(next).getSemanticsData();
          expect(button.flagsCollection.isButton, isTrue);
          expect(button.hasAction(SemanticsAction.tap), isTrue);
          expect(find.text('下一篇'), findsOneWidget);
          expect(find.text('上一篇'), hasPrevious ? findsOneWidget : findsNothing);

          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(
            tester.widget<PostDetailPage>(find.byType(PostDetailPage)).postId,
            26,
          );
          expect(api.calls, contains('post:26'));
          expect(api.calls, isNot(contains('post:23')));
          expect(find.text(_next.title), findsOneWidget);
          await tester.tap(
            find.byIcon(Icons.arrow_back_ios_new_rounded).hitTestable(),
          );
          await tester.pumpAndSettle();
          expect(find.byType(PostsPage), findsOneWidget);
          expect(find.text(_post.title).hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  testWidgets('community related retry restores only that section in place', (
    tester,
  ) async {
    final api = _ArticleApi(longBody: true);
    await _openArticle(tester, api, viaFeed: true);
    expect(find.text(_paragraph).hitTestable(), findsOneWidget);
    api.adjacent.complete(const HgPostAdjacent(previous: _previous));
    api.related.completeError(
      const HgApiException('相关阅读暂时不可用', statusCode: 503),
    );
    await tester.pumpAndSettle();

    final detail = find.byType(PostDetailPage);
    final scrollable = find.descendant(
      of: detail,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final retry = find.text('相关阅读加载失败，重试').hitTestable();
    expect(retry, findsOneWidget, reason: '只有相关阅读失败时，读者应能在正文下方单独恢复它');
    expect(find.text(_lastParagraph).hitTestable(), findsOneWidget);
    expect(find.text(_previous.title).hitTestable(), findsOneWidget);
    final offset = position.pixels;
    expect(offset, greaterThan(0));
    final before = [...api.calls];

    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(find.text('正在重试相关阅读…').hitTestable(), findsOneWidget);
    expect(api.calls, [...before, 'related:24']);
    expect(position.pixels, closeTo(offset, 1));
    expect(find.text(_lastParagraph).hitTestable(), findsOneWidget);

    api.relatedRetry.complete(_relatedPage);
    await tester.pumpAndSettle();
    expect(position.pixels, closeTo(offset, 1));
    expect(find.text(_lastParagraph).hitTestable(), findsOneWidget);
    expect(find.text(_previous.title).hitTestable(), findsOneWidget);
    expect(retry, findsNothing);
    expect(api.calls, [...before, 'related:24']);

    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.text(_related.title).hitTestable());
    await tester.pumpAndSettle();
    expect(tester.widget<PostDetailPage>(detail).postId, 25);
    await tester.tap(
      find.byIcon(Icons.arrow_back_ios_new_rounded).hitTestable(),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PostsPage), findsOneWidget);
    expect(find.text(_post.title).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'an empty related retry reports no recommendations, not failure',
    (tester) async {
      final api = _ArticleApi();
      await _openArticle(tester, api);
      api.adjacent.complete(const HgPostAdjacent());
      api.related.completeError(const HgApiException('相关阅读暂时不可用'));
      await tester.pumpAndSettle();

      final retry = find.text('相关阅读加载失败，重试').hitTestable();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      api.relatedRetry.complete(_emptyPage);
      await tester.pumpAndSettle();
      expect(find.text('暂无相关阅读').hitTestable(), findsOneWidget);
      expect(retry, findsNothing);
      expect(find.text(_paragraph).hitTestable(), findsOneWidget);
      expect(api.calls, ['post:24', 'adjacent:24', 'related:24', 'related:24']);
      expect(tester.takeException(), isNull);
    },
  );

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
