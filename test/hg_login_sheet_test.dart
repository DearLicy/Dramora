import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/pages/login_sheet.dart';
import 'package:guomu/hg/widgets/hg_adaptive_sheet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PendingLoginAuth extends AuthController {
  _PendingLoginAuth(super.api, super.prefs);

  final attempts = <Completer<void>>[];

  @override
  Future<void> login(String username, String password) {
    final response = Completer<void>();
    attempts.add(response);
    return response.future;
  }
}

final _caller = find.text('从本页登录');
final _submit = find.byKey(const ValueKey('hg-login-submit'));

Future<_PendingLoginAuth> _openLoginFromPage(
  WidgetTester tester,
  List<bool?> results,
) async {
  tester.view.physicalSize = const Size(390, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final auth = _PendingLoginAuth(HgApi(baseUrl: 'https://example.test'), prefs);
  await tester.pumpWidget(
    ChangeNotifierProvider<AuthController>(
      create: (_) => auth,
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () async {
                        results.add(await showLoginSheet(context));
                      },
                      child: const Text('从本页登录'),
                    ),
                  ),
                ),
              ),
              child: const Text('打开内容页'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开内容页'));
  await tester.pumpAndSettle();
  await tester.tap(_caller);
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const ValueKey('hg-login-username')),
    'fixture',
  );
  await tester.enterText(
    find.byKey(const ValueKey('hg-login-password')),
    'fixture123',
  );
  await tester.ensureVisible(_submit);
  await tester.tap(_submit);
  await tester.pump();
  expect(auth.attempts, hasLength(1));
  expect(results, isEmpty);
  return auth;
}

void main() {
  testWidgets('login sheet uses its drag handle instead of a close button', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showHgAdaptiveSheetBuilder<bool>(
                context,
                childScrollable: true,
                builder: (_) => const LoginSheet(),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('登录黄果'), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(find.byKey(const ValueKey('hg-adaptive-sheet')), findsOneWidget);
  });

  testWidgets('login sheet shows an expired-session message', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: LoginSheet(initialMessage: '登录状态已失效，请重新登录')),
      ),
    );

    expect(find.text('登录状态已失效，请重新登录'), findsOneWidget);
    expect(find.text('登录黄果'), findsOneWidget);
  });

  testWidgets('a login confirmed during dismissal does not pop its caller', (
    tester,
  ) async {
    final results = <bool?>[];
    final auth = await _openLoginFromPage(tester, results);
    final sheet = tester.element(find.byType(LoginSheet));
    await tester.tapAt(const Offset(30, 100));
    await tester.pump();
    expect(results, [null]);
    expect(sheet.mounted, isTrue, reason: '还在退出动画中，不是已经销毁');

    auth.attempts.single.complete();
    await tester.pumpAndSettle();
    expect(find.byType(LoginSheet), findsNothing);
    expect(_caller.hitTestable(), findsOneWidget);
    expect(results, [null]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed login can retry and success closes only the login sheet', (
    tester,
  ) async {
    final results = <bool?>[];
    final auth = await _openLoginFromPage(tester, results);
    auth.attempts.single.completeError(Exception('合成登录暂不可用'));
    await tester.pumpAndSettle();
    final error = find.text('合成登录暂不可用');
    expect(error, findsOneWidget);
    expect(results, isEmpty);

    await tester.ensureVisible(_submit);
    await tester.tap(_submit);
    await tester.pump();
    expect(auth.attempts, hasLength(2));
    expect(error, findsNothing);
    auth.attempts.last.complete();
    await tester.pumpAndSettle();
    expect(find.byType(LoginSheet), findsNothing);
    expect(_caller.hitTestable(), findsOneWidget);
    expect(results, [true]);
    expect(tester.takeException(), isNull);
  });
}
