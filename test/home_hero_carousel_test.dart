import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/home_page.dart';

HgHomeBanner _banner(int id, String title) =>
    HgHomeBanner(id: id, videoId: id, title: title, image: '', description: '');

Widget _host(
  List<HgHomeBanner> banners, {
  bool tickerEnabled = true,
  bool reduceMotion = false,
}) {
  return MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
      child: child!,
    ),
    home: Scaffold(
      body: TickerMode(
        enabled: tickerEnabled,
        child: HomeHeroCarousel(banners: banners, onTap: (_) {}),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'reduced motion stops automatic slides but allows manual swipes',
    (tester) async {
      final banners = [_banner(1, '第一张'), _banner(2, '第二张'), _banner(3, '第三张')];
      await tester.pumpWidget(_host(banners, reduceMotion: true));
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('第一张').hitTestable(), findsOneWidget);
      expect(find.text('第二张').hitTestable(), findsNothing);

      await tester.drag(find.byType(PageView), const Offset(-440, 0));
      await tester.pumpAndSettle();
      expect(find.text('第二张').hitTestable(), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('第二张').hitTestable(), findsOneWidget);
      expect(find.text('第三张').hitTestable(), findsNothing);
    },
  );

  testWidgets(
    'changing reduced motion cancels and restarts the carousel timer',
    (tester) async {
      final banners = [_banner(1, '第一张'), _banner(2, '第二张')];
      await tester.pumpWidget(_host(banners));
      await tester.pump(const Duration(seconds: 3));

      await tester.pumpWidget(_host(banners, reduceMotion: true));
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('第一张').hitTestable(), findsOneWidget);

      await tester.pumpWidget(_host(banners));
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('第一张').hitTestable(), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('第二张').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'enabling reduced motion stops an automatic transition in flight',
    (tester) async {
      final banners = [_banner(1, '第一张'), _banner(2, '第二张')];
      await tester.pumpWidget(_host(banners));
      final controller = tester
          .widget<PageView>(find.byType(PageView))
          .controller!;
      final initialPage = controller.page!;
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 45));
      expect(controller.page, greaterThan(initialPage));
      expect(controller.page, lessThan(initialPage + 0.5));

      await tester.pumpWidget(_host(banners, reduceMotion: true));
      await tester.pumpAndSettle();
      expect(controller.page, closeTo(initialPage, 0.001));
      expect(find.text('第一张').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('carousel starts on the first aligned slide and advances', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host([_banner(1, '第一张'), _banner(2, '第二张'), _banner(3, '第三张')]),
    );
    await tester.pump();
    expect(find.text('第一张').hitTestable(), findsOneWidget);
    expect(find.text('第二张').hitTestable(), findsNothing);

    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('第二张').hitTestable(), findsOneWidget);
  });

  testWidgets('carousel does not advance while its tab is offstage', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host([_banner(1, '第一张'), _banner(2, '第二张')], tickerEnabled: false),
    );
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('第一张').hitTestable(), findsOneWidget);
    expect(find.text('第二张').hitTestable(), findsNothing);
  });
}
