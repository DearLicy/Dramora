import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/creator_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _creator = HgUser(id: 2, username: 'creator', nickname: '测试创作者');
const _viewer = HgUser(id: 1, username: 'viewer', nickname: '测试观众');

const _works = HgPage<HgVideoCard>(
  items: [HgVideoCard(id: 9, title: '独立加载的作品', cover: '')],
  pagination: HgPagination(page: 1, pages: 1, size: 24, total: 1),
);

final _worksCard = find.byWidgetPredicate(
  (widget) => widget is HgVideoGridCard && widget.video.id == 9,
);

class _CreatorApi extends HgApi {
  _CreatorApi({
    this.initialProfile,
    this.initialWorks,
    this.paginatedWorks = false,
  })
    : super(baseUrl: 'https://example.test');

  final Completer<HgUser>? initialProfile;
  final Completer<HgPage<HgVideoCard>>? initialWorks;
  final bool paginatedWorks;
  bool failNextWorks = true;
  final workPages = <int>[];
  final followRequests = <({int id, bool on, Completer<void> response})>[];
  int profileRequests = 0;
  int worksRequests = 0;

  @override
  Future<HgUser> user(int userId) async {
    profileRequests++;
    return (profileRequests == 1 ? initialProfile?.future : null) ??
        Future.value(_creator);
  }

  @override
  Future<HgPage<HgVideoCard>> videosByUser(
    int userId, {
    int page = 1,
    int size = 20,
  }) async {
    worksRequests++;
    workPages.add(page);
    if (paginatedWorks) {
      if (page == 2 && failNextWorks) {
        throw const HgApiException('合成下一页读取失败', statusCode: 503);
      }
      return HgPage(
        items: page == 1
            ? [
                for (var i = 1; i <= 12; i++)
                  HgVideoCard(id: i, title: '合成作品 $i', cover: ''),
              ]
            : const [HgVideoCard(id: 13, title: '恢复的作品', cover: '')],
        pagination: HgPagination(page: page, pages: 2, total: 13),
      );
    }
    return (worksRequests == 1 ? initialWorks?.future : null) ??
        Future.value(_works);
  }

  @override
  Future<void> follow(int userId, bool on) {
    final response = Completer<void>();
    followRequests.add((id: userId, on: on, response: response));
    return response.future;
  }
}

Future<void> _openCreator(
  WidgetTester tester,
  _CreatorApi api, {
  bool preloaded = true,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({
    'guomu.hg.token': 'test-token',
    'guomu.hg.user': jsonEncode(_viewer.toJson()),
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
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => CreatorPage(
                    userId: 2,
                    preloaded: preloaded ? _creator : null,
                  ),
                ),
              ),
              child: const Text('打开创作者'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开创作者'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
}

void main() {
  testWidgets(
    'a slow and failing works request does not hide profile or follow',
    (tester) async {
      final pending = Completer<HgPage<HgVideoCard>>();
      final api = _CreatorApi(initialWorks: pending);
      await _openCreator(tester, api, preloaded: false);
      expect(find.text(_creator.nickname), findsOneWidget);
      await tester.tap(find.text('关注'));
      await tester.pump();
      api.followRequests.single.response.complete();
      await tester.pump();
      expect(find.text('已关注'), findsOneWidget);

      pending.completeError(Exception('作品暂时无法加载'));
      await tester.pumpAndSettle();
      expect(find.text('作品暂时无法加载'), findsOneWidget);
      expect(find.text('已关注'), findsOneWidget);
      await tester.tap(find.text('重新加载'));
      await tester.pumpAndSettle();
      expect(_worksCard.hitTestable(), findsOneWidget);
      expect(find.text('已关注'), findsOneWidget);
      expect(api.profileRequests, 1);
      expect(api.worksRequests, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('works remain usable before and after a failed profile request', (
    tester,
  ) async {
    final pending = Completer<HgUser>();
    final api = _CreatorApi(initialProfile: pending);
    await _openCreator(tester, api, preloaded: false);
    expect(_worksCard.hitTestable(), findsOneWidget);

    pending.completeError(Exception('资料加载失败'));
    await tester.pumpAndSettle();
    expect(_worksCard.hitTestable(), findsOneWidget);
    await tester.tap(find.text('重试资料'));
    await tester.pumpAndSettle();
    expect(find.text(_creator.nickname), findsOneWidget);
    expect(_worksCard.hitTestable(), findsOneWidget);
    expect(api.profileRequests, 2);
    expect(api.worksRequests, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('creator list keeps its works and retries only the failed page', (
    tester,
  ) async {
    final api = _CreatorApi(paginatedWorks: true);
    await _openCreator(tester, api);
    await tester.pumpAndSettle();
    Finder card(int id) => find.byWidgetPredicate(
      (widget) => widget is HgVideoGridCard && widget.video.id == id,
    );
    expect(card(1), findsOneWidget);
    expect(find.text(_creator.nickname), findsOneWidget);
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(card(12), findsOneWidget);
    expect(api.workPages, [1, 2]);
    expect(find.byType(HgErrorState), findsNothing);
    final retry = find.text('下一页加载失败，重试');
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    expect(retry.hitTestable(), findsOneWidget);

    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(card(1), findsOneWidget);
    expect(find.text(_creator.nickname), findsOneWidget);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(api.workPages, [1, 2]);

    api.failNextWorks = false;
    await tester.tap(retry.hitTestable());
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(card(13), findsOneWidget);
    expect(retry, findsNothing);
    expect(api.workPages, [1, 2, 2]);
    expect(api.profileRequests, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('repeated taps do not issue an unfollow before follow confirms', (
    tester,
  ) async {
    final api = _CreatorApi();
    await _openCreator(tester, api);
    final action = find.byType(FilledButton);
    await tester.tap(action);
    await tester.pump();
    await tester.tap(action);
    await tester.pump();

    expect(api.followRequests.map((r) => (r.id, r.on)), [(2, true)]);
    expect(find.text('处理中'), findsOneWidget);
    expect(tester.widget<FilledButton>(action).onPressed, isNull);
    api.followRequests.first.response.complete();
    await tester.pumpAndSettle();
    expect(find.text('已关注'), findsOneWidget);
    await tester.tap(action);
    await tester.pump();
    expect(api.followRequests.map((r) => r.on), [true, false]);
    api.followRequests.last.response.complete();
    await tester.pumpAndSettle();
    expect(find.text('关注'), findsOneWidget);
  });

  testWidgets('a delayed profile response does not undo a confirmed follow', (
    tester,
  ) async {
    final delayed = Completer<HgUser>();
    final api = _CreatorApi(initialProfile: delayed);
    await _openCreator(tester, api);
    await tester.tap(find.text('关注'));
    await tester.pump();
    api.followRequests.single.response.complete();
    await tester.pump();
    expect(find.text('已关注'), findsOneWidget);

    delayed.complete(_creator);
    await tester.pumpAndSettle();
    expect(find.text('已关注'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed follow keeps the old state and can be retried', (
    tester,
  ) async {
    final api = _CreatorApi();
    await _openCreator(tester, api);
    await tester.tap(find.text('关注'));
    await tester.pump();
    api.followRequests.single.response.completeError(Exception('关注失败，请重试'));
    await tester.pumpAndSettle();
    expect(find.text('关注失败，请重试'), findsOneWidget);
    expect(find.text('关注'), findsOneWidget);

    await tester.tap(find.text('关注'));
    await tester.pump();
    expect(api.followRequests.map((r) => r.on), [true, true]);
    api.followRequests.last.response.complete();
    await tester.pumpAndSettle();
    expect(find.text('已关注'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
