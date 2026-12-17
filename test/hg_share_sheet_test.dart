import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/widgets/hg_share_sheet.dart';

const _title = '测试短剧';
const _url = 'https://example.test/drama/31';

Future<void> _openShare(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildHgTheme(Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showHgShareSheet(context, title: _title, url: _url),
            child: const Text('打开分享'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开分享'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'failed clipboard writes leave a selectable link and allow retry',
    (tester) async {
      final writes = <String>[];
      final channel = tester.binding.defaultBinaryMessenger;
      channel.setMockMethodCallHandler(SystemChannels.platform, (
        request,
      ) async {
        if (request.method == 'Clipboard.setData') {
          writes.add((request.arguments as Map)['text'] as String);
          if (writes.length == 1) {
            throw PlatformException(code: 'clipboard-unavailable');
          }
        }
        return null;
      });
      addTearDown(
        () => channel.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await _openShare(tester);
      await tester.tap(find.text('复制链接'));
      await tester.pumpAndSettle();

      expect(writes, ['$_title\n$_url']);
      expect(tester.takeException(), isNull);
      expect(find.text('自动复制失败，可重试或手动选择链接'), findsOneWidget);
      final fallback = find.byWidgetPredicate(
        (widget) => widget is SelectableText && widget.data == _url,
      );
      expect(fallback.hitTestable(), findsOneWidget);
      expect(find.text('分享到'), findsOneWidget);

      await tester.tap(find.text('复制链接'));
      await tester.pump();
      expect(writes, ['$_title\n$_url', '$_title\n$_url']);
      expect(find.text('已复制'), findsOneWidget);
      expect(fallback, findsNothing);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('分享到'), findsNothing);
      expect(find.text('打开分享'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
