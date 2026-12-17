import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/widgets/hg_components.dart';

Widget _host({required bool tickerEnabled, bool disableAnimations = false}) {
  return MaterialApp(
    home: TickerMode(
      enabled: tickerEnabled,
      child: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: const Scaffold(body: SingleChildScrollView(child: HgLoading())),
      ),
    ),
  );
}

void main() {
  testWidgets('loading shimmer renders in both active and offstage tabs', (
    tester,
  ) async {
    await tester.pumpWidget(_host(tickerEnabled: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(HgLoading), findsOneWidget);

    await tester.pumpWidget(_host(tickerEnabled: false));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(HgLoading), findsOneWidget);

    await tester.pumpWidget(_host(tickerEnabled: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'Reduce Motion keeps a visible static loader and can be toggled',
    (tester) async {
      await tester.pumpWidget(_host(tickerEnabled: true));
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.binding.transientCallbackCount, greaterThan(0));

      await tester.pumpWidget(
        _host(tickerEnabled: true, disableAnimations: true),
      );
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(HgLoading), findsOneWidget);
      expect(find.byType(GridView), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);

      await tester.pumpWidget(_host(tickerEnabled: true));
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.binding.transientCallbackCount, greaterThan(0));
    },
  );
}
