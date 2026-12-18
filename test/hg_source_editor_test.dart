import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/pages/settings_page.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_adaptive_sheet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Uses the platform test store to control disk writes without a runtime dependency.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _startSource = 'https://current.example.test';
const _firstSource = 'https://alpha.example.test';
const _lastSource = 'https://beta.example.test';
const _poolKey = 'flutter.guomu.hg.sources.v3';

class _DelayedSourceStore extends InMemorySharedPreferencesStore {
  _DelayedSourceStore({required bool automatic})
    : super.withData({
        _poolKey: jsonEncode({
          'version': 3,
          'active': _startSource,
          'automatic_selection': automatic,
          'sources': [
            for (final url in [_startSource, _firstSource, _lastSource])
              {'base_url': url},
          ],
        }),
      });

  final firstSave = Completer<void>();
  int poolWrites = 0;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key == _poolKey && poolWrites++ == 0) await firstSave.future;
    return super.setValue(valueType, key, value);
  }
}

void main() {
  test('official generated source arrays support changing domain families', () {
    final sources = parseHgPublisherSources(
      "var subdomains=['thu', // comment\n'pku']; var urls=['new-example.cc/'];",
    );
    expect(sources, [
      'https://thu.new-example.cc',
      'https://pku.new-example.cc',
    ]);
    expect(
      parseHgPublisherSources(
        "var subdomains=['../bad'];var urls=['127.0.0.1/'];",
      ),
      isEmpty,
    );
  });

  for (final automatic in [true, false]) {
    testWidgets(
      'a slow first source choice cannot override a newer tap (auto=$automatic)',
      (tester) async {
        tester.view.physicalSize = const Size(430, 930);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final previous = SharedPreferencesStorePlatform.instance;
        final store = _DelayedSourceStore(automatic: automatic);
        SharedPreferences.resetStatic();
        SharedPreferencesStorePlatform.instance = store;
        addTearDown(() {
          if (!store.firstSave.isCompleted) store.firstSave.complete();
          SharedPreferencesStorePlatform.instance = previous;
          SharedPreferences.resetStatic();
        });
        final prefs = await SharedPreferences.getInstance();
        final source = SourceController(prefs);
        addTearDown(source.dispose);
        final api = HgApi(baseUrl: _startSource);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider<HgApi>.value(value: api),
              ChangeNotifierProvider.value(value: source),
            ],
            child: MaterialApp(
              theme: buildHgTheme(Brightness.light),
              home: const Scaffold(body: HgSourceEditorSheet()),
            ),
          ),
        );
        expect(source.automaticSelection, automatic);
        expect(source.baseUrl, _startSource);
        final first = find.widgetWithText(ListTile, 'alpha.example.test');
        final last = find.widgetWithText(ListTile, 'beta.example.test');

        await tester.tap(first);
        await tester.pump();
        expect(store.poolWrites, 1);
        await tester.tap(last);
        await tester.pump();
        expect(source.baseUrl, _lastSource);
        expect(store.firstSave.isCompleted, isFalse);

        store.firstSave.complete();
        await tester.pumpAndSettle();
        expect(source.baseUrl, _lastSource);
        expect(source.automaticSelection, isFalse);
        expect(api.baseUrl, _lastSource);
        expect(
          find.descendant(of: last, matching: find.textContaining('正在使用')),
          findsOneWidget,
        );

        await prefs.reload();
        final reopened = SourceController(prefs);
        addTearDown(reopened.dispose);
        expect(reopened.baseUrl, _lastSource);
        expect(reopened.automaticSelection, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final size in [const Size(320, 700), const Size(844, 390)]) {
    testWidgets('source editor supports selection and manual input at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final api = HgApi(baseUrl: 'https://example.test');
      final source = SourceController(
        prefs,
        probeSource: (address) async => HgSourceProbeResult(
          baseUrl: address,
          available: true,
          latency: const Duration(milliseconds: 50),
        ),
      );
      addTearDown(source.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<HgApi>.value(value: api),
            ChangeNotifierProvider.value(value: source),
          ],
          child: MaterialApp(
            theme: buildHgTheme(Brightness.dark),
            home: const Scaffold(body: HgSourceEditorSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('连接与数据源'), findsOneWidget);
      expect(find.text('当前连接'), findsOneWidget);
      await tester.tap(find.text('自动选择最佳线路'));
      await tester.pumpAndSettle();
      expect(source.automaticSelection, isFalse);
      final add = find.text('添加自定义地址');
      await tester.scrollUntilVisible(
        add,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(add);
      await tester.pumpAndSettle();
      final input = find.byType(TextField);
      await tester.ensureVisible(input);
      await tester.pumpAndSettle();
      await tester.enterText(input, 'https://new.example.cc');
      final confirm = find.text('验证并添加');
      await tester.ensureVisible(confirm);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(source.sources, contains('https://new.example.cc'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('recovery source sheet can be dismissed after using a source', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = HgApi(baseUrl: 'https://example.test');
    final source = SourceController(
      prefs,
      probeSource: (address) async => HgSourceProbeResult(
        baseUrl: address,
        available: true,
        latency: const Duration(milliseconds: 40),
      ),
    );
    addTearDown(source.dispose);

    bool dismissed = false;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<HgApi>.value(value: api),
          ChangeNotifierProvider.value(value: source),
        ],
        child: MaterialApp(
          theme: buildHgTheme(Brightness.dark),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () async {
                    dismissed =
                        await showHgAdaptiveSheetBuilder<bool>(
                          context,
                          isDismissible: true,
                          enableDrag: true,
                          childScrollable: true,
                          builder: (_) =>
                              const HgSourceEditorSheet(recovery: true),
                        ) ??
                        false;
                  },
                  child: const Text('open recovery'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await source.probeSources();
    await tester.tap(find.text('open recovery'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hg-adaptive-sheet')), findsOneWidget);

    final continueButton = find.text('继续使用');
    await tester.ensureVisible(continueButton);
    await tester.pumpAndSettle();
    await tester.tap(continueButton);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('hg-adaptive-sheet')), findsNothing);
    expect(dismissed, isFalse);
    expect(tester.takeException(), isNull);
  });
}
