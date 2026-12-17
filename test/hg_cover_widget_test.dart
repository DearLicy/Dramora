import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/widgets/secure_cover.dart';

const _testPng =
    'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAMCAIAAADQ/GvKAAAAFElEQVR4nGPkqtjCgA0wYRUd0RIAd30BTvSjg0kAAAAASUVORK5CYII=';

void main() {
  late Directory scratch;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('dramora-cover-test');
    HgCoverRepository.instance.clear();
  });
  tearDown(() async {
    HgCoverRepository.instance.clear();
    await scratch.delete(recursive: true);
  });

  Future<void> mount(WidgetTester tester, String url) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: HgCoverImage(
              url: url,
              title: 'Cover fixture',
              width: 160,
              height: 240,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('a downloaded cover decodes and its bytes can be reused', (
    tester,
  ) async {
    final file = await tester.runAsync(
      () => File(
        '${scratch.path}/saved-cover.png',
      ).writeAsBytes(base64Decode(_testPng)),
    );
    final url = file!.uri.toString();
    final repo = HgCoverRepository.instance;
    await tester.runAsync(() async {
      final first = await repo.load(url);
      expect(first, base64Decode(_testPng));
      expect(await repo.load(url), same(first));
      await mount(tester, url);
    });
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    final context = tester.element(find.byType(Image));
    final image = tester.widget<Image>(find.byType(Image));
    await tester.runAsync(() => precacheImage(image.image, context));
    await tester.pumpAndSettle();
    final raw = tester.widget<RawImage>(find.byType(RawImage));
    expect(raw.image, isNotNull);
    expect(find.text('Cover fixture'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a missing local cover shows the title instead of a crash', (
    tester,
  ) async {
    final url = File('${scratch.path}/missing.png').uri.toString();
    final repo = HgCoverRepository.instance;
    await tester.runAsync(() async {
      await mount(tester, url);
      await expectLater(repo.load(url), throwsA(isA<Exception>()));
    });
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    expect(find.text('Cover fixture'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
