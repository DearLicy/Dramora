import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/models/hg_announcement.dart';
import 'package:guomu/hg/pages/announcement_sheet.dart';
import 'package:guomu/hg/pages/announcements_page.dart';
import 'package:guomu/hg/services/hg_announcement_service.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

HgAnnouncement _announcement() => HgAnnouncement.fromJson({
  'id': 'announcement-1',
  'type': 'notice',
  'priority': 'important',
  'title': '欢迎使用果幕',
  'body': '果幕公告中心正式启用。\n\n以后新项目与活动会在这里发布。',
  'published_at': '2020-01-01T00:00:00Z',
  'expires_at': null,
  'action': null,
});

void main() {
  testWidgets(
    'announcement center separates pending, failed and confirmed empty feeds',
    (tester) async {
      final emptyFeed = jsonEncode({
        'schema_version': 1,
        'updated_at': '2026-11-26T20:00:00Z',
        'announcements': [],
      });
      SharedPreferences.setMockInitialValues({
        HgAnnouncementController.cacheKey: emptyFeed,
      });
      final prefs = await SharedPreferences.getInstance();
      final pending = Completer<void>();
      var succeeds = false;
      final controller = HgAnnouncementController(
        prefs,
        fetcher: (_) async {
          if (succeeds) return emptyFeed;
          await pending.future;
          return null;
        },
      );
      addTearDown(controller.dispose);

      try {
        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: controller,
            child: MaterialApp(
              theme: buildHgTheme(Brightness.light),
              home: const AnnouncementsPage(),
            ),
          ),
        );
        await tester.pump();
        final empty = find.text('暂时没有公告');
        final loading = find.text('正在获取公告…');
        final error = find.text('暂时无法获取远程公告，请点刷新公告重试。');
        expect(loading, findsOneWidget);
        expect(empty, findsNothing);

        pending.complete();
        await tester.pumpAndSettle();
        expect(error, findsOneWidget);
        expect(loading, findsNothing);
        expect(empty, findsNothing);

        succeeds = true;
        await tester.tap(find.byTooltip('刷新公告'));
        await tester.pumpAndSettle();
        expect(error, findsNothing);
        expect(loading, findsNothing);
        expect(empty, findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        if (!pending.isCompleted) {
          pending.complete();
          await tester.pumpAndSettle();
        }
      }
    },
  );

  for (final large in [true, false]) {
    testWidgets('announcement footer is readable with large text: $large', (
      tester,
    ) async {
      final width = large ? 320.0 : 460.0;
      tester.view.physicalSize = Size(width, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final label = large ? '查看本次更新的完整图文说明和使用指引' : '完整说明';
      const title = '合成维护公告';
      final cached = {
        'schema_version': 1,
        'updated_at': '2026-12-01T20:00:00Z',
        'announcements': [
          {
            ..._announcement().toJson(),
            'title': title,
            'action': {'label': label, 'url': 'https://example.test/details'},
          },
        ],
      };
      SharedPreferences.setMockInitialValues({
        HgAnnouncementController.cacheKey: jsonEncode(cached),
        HgAnnouncementController.lastCheckedKey: DateTime.now()
            .toUtc()
            .toIso8601String(),
      });
      final prefs = await SharedPreferences.getInstance();
      final controller = HgAnnouncementController(
        prefs,
        fetcher: (_) async => null,
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            theme: buildHgTheme(Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(large ? 2 : 1)),
              child: child!,
            ),
            home: const AnnouncementsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: 'Card footer must not overflow',
      );
      final date = find.textContaining('2020.01.01');
      final action = find.text(label);
      expect(date.hitTestable(), findsOneWidget);
      expect(action.hitTestable(), findsOneWidget);
      if (large) {
        expect(
          tester.getTopLeft(action).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(date).dy),
        );
      } else {
        expect(
          tester.getCenter(action).dy,
          closeTo(tester.getCenter(date).dy, 1),
        );
      }
      expect(tester.getTopLeft(action).dx, greaterThanOrEqualTo(16));
      expect(tester.getTopRight(action).dx, lessThanOrEqualTo(width - 16));

      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      expect(find.text('今日不再提醒'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('announcement sheet returns both reminder decisions', (
    tester,
  ) async {
    HgAnnouncementDecision? decision;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                decision = await showHgAnnouncementSheet(
                  context,
                  _announcement(),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('欢迎使用果幕'), findsOneWidget);
    expect(find.text('今日不再提醒'), findsOneWidget);
    expect(find.text('下次再通知我'), findsOneWidget);

    await tester.tap(find.text('今日不再提醒'));
    await tester.pumpAndSettle();
    expect(decision, HgAnnouncementDecision.today);
  });

  testWidgets('handled announcement only offers close', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildHgTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showHgAnnouncementSheet(
                context,
                _announcement(),
                handled: true,
              ),
              child: const Text('open handled'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open handled'));
    await tester.pumpAndSettle();
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('今日不再提醒'), findsNothing);
  });

  testWidgets(
    'announcement center updates unread state after acknowledgement',
    (tester) async {
      final feed = {
        'schema_version': 1,
        'updated_at': '2026-11-26T20:00:00Z',
        'announcements': [_announcement().toJson()],
      };
      SharedPreferences.setMockInitialValues({
        HgAnnouncementController.cacheKey: jsonEncode(feed),
        HgAnnouncementController.lastCheckedKey: DateTime.now()
            .toUtc()
            .toIso8601String(),
      });
      final prefs = await SharedPreferences.getInstance();
      final controller = HgAnnouncementController(
        prefs,
        fetcher: (_) async => null,
      );
      await controller.bootstrap();
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            theme: buildHgTheme(Brightness.light),
            home: const AnnouncementsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('未读'), findsOneWidget);

      await tester.tap(find.text('欢迎使用果幕'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下次再通知我'));
      await tester.pumpAndSettle();
      expect(find.text('已读'), findsOneWidget);
    },
  );
}
