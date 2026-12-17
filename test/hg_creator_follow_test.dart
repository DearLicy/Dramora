import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/creator_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _creator = HgUser(id: 2, username: 'creator', nickname: '测试创作者');
const _viewer = HgUser(id: 1, username: 'viewer', nickname: '测试观众');

class _CreatorApi extends HgApi {
  _CreatorApi({this.initialProfile}) : super(baseUrl: 'https://example.test');

  final Completer<HgUser>? initialProfile;
  final followRequests = <({int id, bool on, Completer<void> response})>[];

  @override
  Future<HgUser> user(int userId) async =>
      initialProfile?.future ?? Future.value(_creator);

  @override
  Future<HgPage<HgVideoCard>> videosByUser(
    int userId, {
    int page = 1,
    int size = 20,
  }) async => const HgPage<HgVideoCard>(
    items: [],
    pagination: HgPagination(page: 1, pages: 1, size: 24, total: 0),
  );

  @override
  Future<void> follow(int userId, bool on) {
    final response = Completer<void>();
    followRequests.add((id: userId, on: on, response: response));
    return response.future;
  }
}

Future<void> _openCreator(WidgetTester tester, _CreatorApi api) async {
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
                  builder: (_) =>
                      const CreatorPage(userId: 2, preloaded: _creator),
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
