import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/user_activity_pages.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_adaptive_sheet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _message = HgUserMessage(
  id: 17,
  title: '测试收件箱',
  content: '已经和消息列表一起加载的完整正文。',
  time: '',
);

class _InboxApi extends HgApi {
  _InboxApi() : super(baseUrl: 'https://example.test');

  final reads = <({int id, Completer<void> response})>[];

  @override
  Future<HgPage<HgUserMessage>> myMessages({
    int page = 1,
    int size = 30,
  }) async => const HgPage(
    items: [_message],
    pagination: HgPagination(page: 1, pages: 1, size: 50, total: 1),
  );

  @override
  Future<void> markMessageRead(int messageId) {
    final response = Completer<void>();
    reads.add((id: messageId, response: response));
    return response.future;
  }
}

Future<void> _showInbox(WidgetTester tester, _InboxApi api) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({'guomu.hg.token': 'fixture-token'});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<HgApi>.value(value: api),
        ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
      ],
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: const MyMessagesPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final _sheet = find.byType(HgAdaptiveSheet);
final _bodyInSheet = find.descendant(
  of: _sheet,
  matching: find.text(_message.content),
);

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.text(_message.title));
  await tester.pumpAndSettle();
}

Future<void> _close(WidgetTester tester) async {
  await tester.tapAt(const Offset(20, 100));
  await tester.pumpAndSettle();
  expect(_sheet, findsNothing);
}

void main() {
  testWidgets('opening a message never waits for the read receipt', (
    tester,
  ) async {
    final api = _InboxApi();
    await _showInbox(tester, api);
    await _open(tester);
    expect(api.reads.map((request) => request.id), [17]);
    expect(api.reads.single.response.isCompleted, isFalse);
    expect(_bodyInSheet, findsOneWidget);

    await _close(tester);
    expect(find.text('全部已读'), findsOneWidget);
    await _open(tester);
    expect(_bodyInSheet, findsOneWidget);
    expect(api.reads.map((request) => request.id), [17]);

    api.reads.single.response.complete();
    await tester.pumpAndSettle();
    expect(_bodyInSheet, findsOneWidget);
    await _close(tester);
    expect(find.text('全部已读'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed receipt leaves the message unread and can be retried', (
    tester,
  ) async {
    final api = _InboxApi();
    await _showInbox(tester, api);
    await _open(tester);
    expect(_bodyInSheet, findsOneWidget);

    api.reads.single.response.completeError(const HgApiException('模拟离线'));
    await tester.pumpAndSettle();
    expect(_bodyInSheet, findsOneWidget);
    await _close(tester);
    expect(find.text('全部已读'), findsOneWidget);
    await _open(tester);
    expect(_bodyInSheet, findsOneWidget);
    expect(api.reads.map((request) => request.id), [17, 17]);
    api.reads.last.response.complete();
    await tester.pumpAndSettle();
    await _close(tester);
    expect(find.text('全部已读'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });
}
