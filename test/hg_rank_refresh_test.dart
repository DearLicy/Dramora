import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/pages/rank_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:provider/provider.dart';

class _Ranks {
  final requests = <String>[];
  String hotTitle = '合成旧榜首';
  bool failHot = false;

  HgApi createApi() {
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final path = options.uri.path;
            requests.add(path);
            final hot = path == '/api/ranks/hot';
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: hot && failHot ? 503 : 200,
                data: {
                  'status': 1,
                  'data': {
                    'items': [
                      {
                        'rank': 1,
                        'video_id': hot ? 1 : 2,
                        'title': hot ? hotTitle : '合成推荐榜首',
                      },
                    ],
                  },
                },
              ),
            );
          },
        ),
      );
    addTearDown(() => dio.close(force: true));
    return HgApi(baseUrl: 'https://example.test', dio: dio);
  }
}

Future<void> _mount(WidgetTester tester, _Ranks fixture) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    Provider<HgApi>.value(
      value: fixture.createApi(),
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: const Scaffold(body: RankPage()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _refreshHot(WidgetTester tester) async {
  await tester.drag(
    find.byKey(const PageStorageKey<String>('rank-hot')),
    const Offset(0, 360),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'pulling to refresh requests fresh rankings even with a valid cache',
    (tester) async {
      final fixture = _Ranks();
      await _mount(tester, fixture);
      expect(find.text('合成旧榜首'), findsWidgets);
      expect(fixture.requests, ['/api/ranks/hot']);

      fixture.hotTitle = '合成新榜首';
      await _refreshHot(tester);
      expect(fixture.requests, ['/api/ranks/hot', '/api/ranks/hot']);
      expect(find.text('合成旧榜首'), findsNothing);
      expect(find.text('合成新榜首'), findsWidgets);

      await tester.tap(find.text('推荐榜'));
      await tester.pumpAndSettle();
      expect(find.text('合成推荐榜首'), findsWidgets);
      await tester.tap(find.text('热播榜'));
      await tester.pumpAndSettle();
      expect(find.text('合成新榜首'), findsWidgets);
      expect(fixture.requests, [
        '/api/ranks/hot',
        '/api/ranks/hot',
        '/api/ranks/recommend',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('failed refresh keeps current rankings and can retry', (
    tester,
  ) async {
    final fixture = _Ranks();
    await _mount(tester, fixture);
    fixture.failHot = true;
    await _refreshHot(tester);

    expect(fixture.requests, ['/api/ranks/hot', '/api/ranks/hot']);
    expect(find.text('合成旧榜首'), findsWidgets);
    final retry = find.text('刷新失败，重试');
    expect(retry.hitTestable(), findsOneWidget);

    fixture.failHot = false;
    fixture.hotTitle = '合成恢复后的榜首';
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(fixture.requests, List.filled(3, '/api/ranks/hot'));
    expect(find.text('合成旧榜首'), findsNothing);
    expect(find.text('合成恢复后的榜首'), findsWidgets);
    expect(retry, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
