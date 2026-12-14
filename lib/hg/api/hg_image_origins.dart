import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/hg_models.dart';

/// Only the bundled and GitHub source manifests can change the cover hosts.
/// Keep model URLs stable so existing history and downloaded covers still work.
class HgImageOrigins extends ChangeNotifier {
  static final instance = HgImageOrigins();
  static const _key = 'guomu.hg.imageOrigins.v1';
  static const _defaults = [kHgImageOrigin, 'https://new2.hfdqcn.cn'];
  static const _legacy = {
    'pic.drleao.cn',
    'drleao.cn',
    'pic.aluxvl.cn',
    'pic.qnlycc.cn',
    'new2.qnlycc.cn',
    'new.qnlycc.cn',
    'image.qnlycc.cn',
    'new.hfdqcn.cn',
    'image.hfdqcn.cn',
  };
  static final _httpsOrigin = RegExp(
    r'^https://(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$',
  );

  int _version = 0;
  List<String> _origins = _defaults;
  final _cooldown = <String, DateTime>{};

  void restore(SharedPreferences prefs) {
    final raw = prefs.getString(_key);
    if (raw == null) return;
    try {
      final saved = jsonDecode(raw);
      if (saved is Map) apply(saved);
    } on FormatException {
      // A corrupt local preference must not block app startup.
    }
  }

  void apply(Map manifest, {SharedPreferences? prefs}) {
    final version = manifest['version'];
    final values = manifest['image_origins'];
    if (version is! int || version <= _version || values is! List) return;
    final verified = values
        .whereType<String>()
        .where(
          (value) =>
              _httpsOrigin.hasMatch(value) &&
              !value.endsWith('.local') &&
              !value.endsWith('.internal') &&
              !value.endsWith('.localhost'),
        )
        .toSet()
        .take(4)
        .toList();
    if (verified.isEmpty) return;
    _version = version;
    if (prefs != null) {
      prefs.setString(
        _key,
        jsonEncode({'version': version, 'image_origins': verified}),
      );
    }
    final next = {...verified, ..._defaults}.toList();
    if (listEquals(_origins, next)) return;
    _origins = next;
    _cooldown.clear();
    notifyListeners();
  }

  List<String> candidates(String value) {
    if (value.startsWith('/') &&
        !value.startsWith('//') &&
        !value.startsWith('/upload')) {
      return [value]; // device-local cover, never send its path to a CDN
    }
    final original = Uri.tryParse(value);
    final uri = original?.hasScheme == true
        ? original
        : Uri.tryParse(resolveHgMediaUrl(value));
    if (uri == null ||
        !['https', 'http'].contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        (!_legacy.contains(uri.host) &&
            !_origins.contains('https://${uri.host}'))) {
      return [value];
    }
    final now = DateTime.now();
    _cooldown.removeWhere((_, until) => !until.isAfter(now));
    return [
      for (final cooling in [false, true])
        for (final origin in _origins)
          if (_cooldown.containsKey(origin) == cooling)
            uri
                .replace(scheme: 'https', host: Uri.parse(origin).host)
                .toString(),
    ];
  }

  void connectionFailed(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty) {
      return;
    }
    final origin = uri.origin;
    if (_origins.contains(origin)) {
      _cooldown[origin] = DateTime.now().add(const Duration(minutes: 2));
    }
  }

  void succeeded(String url) {
    final uri = Uri.tryParse(url);
    if (uri != null &&
        ['http', 'https'].contains(uri.scheme) &&
        uri.host.isNotEmpty) {
      _cooldown.remove(uri.origin);
    }
  }
}
