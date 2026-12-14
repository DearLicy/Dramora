import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_image_origins.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const old = 'https://pic.qnlycc.cn/upload_01/upload/a%20b.jpg?size=4&x=a%2Fb';
  const fresh = 'https://cdn.example.org';
  const backup = 'https://backup.example.org';
  const manifest = {
    'version': 41,
    'image_origins': [fresh, backup],
  };

  test(
    'the bundled primary and backup cover origins load from the manifest',
    () {
      final current =
          jsonDecode(
                File('assets/data/source_manifest.json').readAsStringSync(),
              )
              as Map;
      final origins = HgImageOrigins()..apply(current);
      final candidates = origins.candidates('/upload_01/upload/a.jpeg');
      expect(
        candidates.first,
        '${current['image_origins'].first}/upload_01/upload/a.jpeg',
      );
      expect(candidates, contains('$kHgImageOrigin/upload_01/upload/a.jpeg'));
      expect(candidates.length, greaterThanOrEqualTo(2));
    },
  );

  test(
    'relative and cached covers migrate, unrelated and local URLs stay intact',
    () {
      final origins = HgImageOrigins()..apply(manifest);
      expect(
        origins.candidates(old).first,
        '$fresh/upload_01/upload/a%20b.jpg?size=4&x=a%2Fb',
      );
      for (final value in [
        '/upload_01/a',
        'upload_01/a',
        '//pic.qnlycc.cn/upload_01/a',
        'https://pic.drleao.cn/upload_01/a',
        '$kHgImageOrigin/upload_01/a',
      ]) {
        expect(origins.candidates(value).first, '$fresh/upload_01/a');
      }
      for (final value in [
        'https://third.example.org/a',
        '/data/user/0/offline/cover.jpg',
        'file:///var/mobile/cover.jpg',
        'https://pic.qnlycc.cn.other.example/a',
      ]) {
        expect(origins.candidates(value), [value]);
      }
    },
  );

  test(
    'a failed CDN is demoted, newer valid configuration refreshes listeners once',
    () {
      final origins = HgImageOrigins()..apply(manifest);
      var changes = 0;
      origins.addListener(() => changes++);
      origins.connectionFailed(origins.candidates(old).first);
      expect(origins.candidates(old).first, startsWith(backup));
      origins.apply({
        'version': 43,
        'image_origins': [
          'https://localhost',
          'http://example.org',
          'https://user@other.example',
          'https://127.0.0.1',
          'https://test.local',
          'https://example.org/path',
        ],
      });
      origins.apply({
        'version': 40,
        'image_origins': ['https://outdated.example'],
      });
      expect(changes, 0);
      origins.apply({
        'version': 42,
        'image_origins': ['https://next.example'],
      });
      expect(
        origins.candidates(old).first,
        startsWith('https://next.example/'),
      );
      expect(changes, 1);
    },
  );

  test(
    'restores remote origins on startup and ignores a stale bundled list',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      HgImageOrigins().apply(manifest, prefs: prefs);
      final restored = HgImageOrigins()
        ..restore(prefs)
        ..apply({
          'version': 40,
          'image_origins': [kHgImageOrigin],
        });
      expect(restored.candidates(old).first, startsWith(fresh));
    },
  );
}
