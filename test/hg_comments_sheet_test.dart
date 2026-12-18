import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/comments_sheet.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CommentsApi extends HgApi {
  _CommentsApi() : super(baseUrl: 'https://example.test');

  @override
  Future<HgCommentPage> comments(
    int videoId,
    int episode, {
    int page = 1,
    int size = 20,
  }) async => HgCommentPage(
    items: const [
      HgComment(
        id: 1,
        userId: 7,
        nickname: '追剧用户',
        text: '这一集节奏很好，评论区也要保持顺手。',
        time: '刚刚',
        likeCount: 12,
        replyCount: 2,
        ipRegion: '上海',
      ),
    ],
    pagination: const HgPagination(page: 1, pages: 1, total: 1),
  );
}

class _DelayedCommentsApi extends _CommentsApi {
  final sent = <String>[];
  final responses = <Completer<void>>[];

  @override
  Future<void> sendComment(
    int videoId,
    int episode,
    String text, {
    int? replyId,
  }) {
    sent.add(text);
    final response = Completer<void>();
    responses.add(response);
    return response.future;
  }
}

class _CommentInteractionsApi extends _CommentsApi {
  final replies = Completer<HgCommentPage>();
  final likeResponse = Completer<void>();
  final actions = <(int, bool)>[];

  @override
  Future<HgCommentPage> commentReplies(
    int videoId,
    int commentId, {
    int page = 1,
    int size = 20,
  }) => replies.future;

  @override
  Future<void> likeComment(int videoId, int commentId, bool liked) {
    actions.add((commentId, liked));
    return likeResponse.future;
  }
}

Future<void> _showSignedInComposer(
  WidgetTester tester,
  _CommentsApi api,
) async {
  const user = HgUser(id: 33, username: 'reader', nickname: '测试用户');
  SharedPreferences.setMockInitialValues({
    'guomu.hg.token': 'test-token',
    'guomu.hg.user': jsonEncode(user.toJson()),
  });
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<HgApi>.value(value: api),
        ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
      ],
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: const Scaffold(
          body: CommentsSheet(
            videoId: 1,
            episode: 1,
            title: '界面回归短剧',
            totalComments: 1,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final fails in [false, true]) {
    testWidgets(
      'opening replies preserves ${fails ? 'independent like rollback' : 'a confirmed like'}',
      (tester) async {
        final api = _CommentInteractionsApi();
        await _showSignedInComposer(tester, api);
        final like = find.byKey(const ValueKey('hg-comment-like-1'));
        final replies = find.byKey(const ValueKey('hg-comment-replies-1'));
        Finder likeCount(String label) =>
            find.descendant(of: like, matching: find.text(label));
        Finder likeIcon(IconData icon) =>
            find.descendant(of: like, matching: find.byIcon(icon));
        const replyText = '这一条是合成回复';

        await tester.tap(replies);
        await tester.pump();
        await tester.tap(like);
        await tester.pump();
        expect(api.actions, [(1, true)]);
        expect(likeCount('13'), findsOneWidget);
        if (!fails) {
          api.likeResponse.complete();
          await tester.pump();
        }

        api.replies.complete(
          const HgCommentPage(
            items: [
              HgComment(
                id: 2,
                userId: 8,
                nickname: '合成读者',
                text: replyText,
                time: '刚刚',
              ),
            ],
            pagination: HgPagination(total: 1),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(replyText, findRichText: true), findsOneWidget);
        if (fails) {
          api.likeResponse.completeError(const HgApiException('模拟点赞失败'));
          await tester.pumpAndSettle();
          expect(likeCount('12'), findsOneWidget);
          expect(likeIcon(Icons.favorite_border_rounded), findsOneWidget);
          expect(find.text(replyText, findRichText: true), findsOneWidget);
          expect(find.text('模拟点赞失败'), findsOneWidget);
        } else {
          expect(likeCount('13'), findsOneWidget);
          expect(likeIcon(Icons.favorite_rounded), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a sent comment does not clear the next draft or its focus', (
    tester,
  ) async {
    final api = _DelayedCommentsApi();
    await _showSignedInComposer(tester, api);
    final editor = find.byType(TextField);
    final send = find.byKey(const ValueKey('hg-comment-send'));
    await tester.enterText(editor, ' 第一条评论 ');
    await tester.tap(send);
    await tester.pump();

    await tester.enterText(editor, '下一条还在写');
    await tester.tap(send);
    await tester.pump();
    expect(api.sent, ['第一条评论']);
    api.responses.single.complete();
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(editor);
    expect(field.controller!.text, '下一条还在写');
    expect(field.focusNode!.hasFocus, isTrue);
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    expect(api.sent, ['第一条评论', '下一条还在写']);
    api.responses.last.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(editor).controller!.text, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed send preserves its draft for retry', (tester) async {
    final api = _DelayedCommentsApi();
    await _showSignedInComposer(tester, api);
    final editor = find.byType(TextField);
    final send = find.byKey(const ValueKey('hg-comment-send'));
    await tester.enterText(editor, '保留的草稿');
    await tester.tap(send);
    await tester.pump();
    api.responses.single.completeError(Exception('发送暂时失败'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(editor).controller!.text, '保留的草稿');
    expect(find.text('发送暂时失败'), findsOneWidget);
    await tester.showKeyboard(editor);
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    expect(api.sent, ['保留的草稿', '保留的草稿']);
    api.responses.last.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(editor).controller!.text, isEmpty);
  });

  testWidgets('comments sheet keeps rounded composer and actions tappable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _CommentsApi();
    final auth = AuthController(api, prefs);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<HgApi>.value(value: api),
          ChangeNotifierProvider.value(value: auth),
        ],
        child: MaterialApp(
          theme: buildHgTheme(Brightness.light),
          home: const Scaffold(
            body: CommentsSheet(
              videoId: 1,
              episode: 1,
              title: '界面回归短剧',
              totalComments: 1,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('追剧用户'), findsOneWidget);
    expect(find.text('登录后参与评论'), findsOneWidget);
    expect(find.byKey(const ValueKey('hg-comment-like-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('hg-comment-replies-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('hg-comment-send')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
