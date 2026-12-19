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
  _InboxApi({this.message = _message}) : super(baseUrl: 'https://example.test');

  final HgUserMessage message;
  final reads = <({int id, Completer<void> response})>[];

  @override
  Future<HgPage<HgUserMessage>> myMessages({
    int page = 1,
    int size = 30,
  }) async => HgPage(
    items: [message],
    pagination: const HgPagination(page: 1, pages: 1, size: 50, total: 1),
  );

  @override
  Future<void> markMessageRead(int messageId) {
    final response = Completer<void>();
    reads.add((id: messageId, response: response));
    return response.future;
  }
}

const _older = HgUserMessage(
  id: 16,
  title: '更早的系统通知',
  content: '仅出现在下一页的模拟通知正文。',
  time: '',
  isRead: true,
);

const _replacement = HgUserMessage(
  id: 18,
  title: '刷新后收到的系统通知',
  content: '这是刷新后的第一页。',
  time: '',
  isRead: true,
);

HgPage<HgUserMessage> _messages(
  int page,
  List<HgUserMessage> items, {
  int pages = 2,
}) => HgPage(
  items: items,
  pagination: HgPagination(page: page, pages: pages, size: 50, total: 51),
);

class _PagedInboxApi extends _InboxApi {
  final requests = <(int, int)>[];
  final olderResponses = <Completer<HgPage<HgUserMessage>>>[];

  @override
  Future<HgPage<HgUserMessage>> myMessages({
    int page = 1,
    int size = 30,
  }) async {
    requests.add((page, size));
    if (page == 1) {
      return requests.length == 1
          ? _messages(1, [_message])
          : _messages(1, [_replacement], pages: 1);
    }
    final next = Completer<HgPage<HgUserMessage>>();
    olderResponses.add(next);
    return next.future;
  }
}

class _RefreshingInboxApi extends _InboxApi {
  int requests = 0;
  final refreshResponse = Completer<HgPage<HgUserMessage>>();

  @override
  Future<HgPage<HgUserMessage>> myMessages({int page = 1, int size = 30}) {
    requests++;
    if (requests == 1) return super.myMessages(page: page, size: size);
    return refreshResponse.future;
  }
}

Future<void> _showInbox(
  WidgetTester tester,
  _InboxApi api, {
  Size viewport = const Size(390, 844),
  double textScale = 1,
}) async {
  tester.view.physicalSize = viewport;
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
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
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
  testWidgets('older inbox messages can be retried and opened', (tester) async {
    final api = _PagedInboxApi();
    await _showInbox(tester, api);
    expect(find.text(_message.title), findsOneWidget);
    expect(api.requests, [(1, 50)]);

    final more = find.text('加载更早消息');
    expect(more.hitTestable(), findsOneWidget);
    await tester.tap(more);
    await tester.pump();
    expect(api.requests, [(1, 50), (2, 50)]);
    expect(find.text(_message.title), findsOneWidget);
    api.olderResponses.single.completeError(const HgApiException('模拟离线'));
    await tester.pumpAndSettle();
    expect(find.text(_message.title), findsOneWidget);
    expect(find.text('暂时无法加载更早消息'), findsOneWidget);

    await tester.tap(find.text('重试加载'));
    await tester.pump();
    expect(api.requests, [(1, 50), (2, 50), (2, 50)]);
    api.olderResponses.last.complete(_messages(2, [_message, _older, _older]));
    await tester.pumpAndSettle();
    expect(find.text(_message.title), findsOneWidget);
    expect(find.text(_older.title).hitTestable(), findsOneWidget);
    expect(more, findsNothing);

    await tester.tap(find.text(_older.title));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: _sheet, matching: find.text(_older.content)),
      findsOneWidget,
    );
    expect(api.reads, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an older page cannot append after the inbox refreshes', (
    tester,
  ) async {
    final api = _PagedInboxApi();
    await _showInbox(tester, api);
    await tester.tap(find.text('加载更早消息'));
    await tester.pump();
    expect(api.requests, [(1, 50), (2, 50)]);

    final indicator = tester.state<RefreshIndicatorState>(
      find.byType(RefreshIndicator),
    );
    unawaited(indicator.show());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(api.requests, [(1, 50), (2, 50), (1, 50)]);
    expect(find.text(_replacement.title), findsOneWidget);

    api.olderResponses.single.complete(_messages(2, [_older]));
    await tester.pumpAndSettle();
    expect(find.text(_replacement.title), findsOneWidget);
    expect(find.text(_message.title), findsNothing);
    expect(find.text(_older.title), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a long message title scrolls with its body on a compact large-text screen',
    (tester) async {
      final message = HgUserMessage(
        id: 27,
        title: List.filled(4, '【系统通知】离线下载和社区公告更新详情，请查看完整使用说明。').join(),
        content: '正文结尾：原来的本机下载与观看记录仍可保留。',
        time: '2026-12-18 22:00',
        isRead: true,
      );
      final api = _InboxApi(message: message);
      await _showInbox(
        tester,
        api,
        viewport: const Size(320, 640),
        textScale: 2,
      );
      await tester.tap(find.text(message.title).hitTestable());
      await tester.pumpAndSettle();

      expect(_sheet, findsOneWidget);
      expect(tester.takeException(), isNull);
      final title = find.descendant(
        of: _sheet,
        matching: find.text(message.title),
      );
      final body = find.descendant(
        of: _sheet,
        matching: find.text(message.content),
      );
      final viewport = find.descendant(
        of: _sheet,
        matching: find.byType(Scrollable),
      );
      expect(title, findsOneWidget);
      expect(tester.widget<Text>(title).maxLines, isNull);
      expect(viewport, findsOneWidget);

      await tester.scrollUntilVisible(body, 150, scrollable: viewport);
      await tester.pumpAndSettle();
      expect(body.hitTestable(), findsOneWidget);
      expect(api.reads, isEmpty);
      await _close(tester);
      expect(find.text(message.title).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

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

  testWidgets('a slow inbox refresh cannot undo a confirmed read receipt', (
    tester,
  ) async {
    final api = _RefreshingInboxApi();
    await _showInbox(tester, api);
    await _open(tester);
    await _close(tester);
    expect(api.reads.map((request) => request.id), [17]);
    expect(api.reads.single.response.isCompleted, isFalse);

    await tester.dragFrom(
      tester.getTopLeft(find.byType(ListView)) + const Offset(190, 100),
      const Offset(0, 460),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.requests, 2);
    expect(api.refreshResponse.isCompleted, isFalse);

    api.reads.single.response.complete();
    await tester.pump();
    api.refreshResponse.complete(
      _messages(1, [_message, _replacement.copyWith(isRead: false)], pages: 1),
    );
    await tester.pumpAndSettle();
    expect(find.text('全部已读'), findsOneWidget);

    await _open(tester);
    expect(_bodyInSheet, findsOneWidget);
    expect(api.reads.map((request) => request.id), [17]);
    await _close(tester);

    await tester.tap(find.text(_replacement.title));
    await tester.pumpAndSettle();
    expect(api.reads.map((request) => request.id), [17, 18]);
    api.reads.last.response.complete();
    await tester.pumpAndSettle();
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
