import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// A cookie issued by one Huangguo source.
///
/// The upstream login endpoint now returns the session in an HttpOnly
/// `_USER_TOKEN_` cookie instead of the JSON body. Native clients cannot rely
/// on a browser cookie jar, so the app keeps a small per-source jar and sends
/// it back only to the source that issued it.
class HgCookie {
  const HgCookie({required this.name, required this.value, this.expiresAt});

  final String name;
  final String value;
  final DateTime? expiresAt;

  bool isExpired(DateTime now) => expiresAt != null && !expiresAt!.isAfter(now);

  Map<String, dynamic> toJson() => {
    'name': name,
    'value': value,
    'expires_at': expiresAt?.millisecondsSinceEpoch ?? 0,
  };

  static HgCookie? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name']?.toString().trim() ?? '';
    final value = raw['value']?.toString() ?? '';
    if (name.isEmpty || value.isEmpty) return null;
    final milliseconds = (raw['expires_at'] as num?)?.toInt() ?? 0;
    return HgCookie(
      name: name,
      value: value,
      expiresAt: milliseconds <= 0
          ? null
          : DateTime.fromMillisecondsSinceEpoch(milliseconds),
    );
  }
}

/// Persistent per-source cookie storage used by the API client for account sessions.
class HgCookieStore {
  HgCookieStore([SharedPreferences? preferences]) : _prefs = preferences {
    _restore();
  }

  static const _storageKey = 'guomu.hg.cookies.v1';
  static const _monthNames = <String, int>{
    'jan': 1,
    'feb': 2,
    'mar': 3,
    'apr': 4,
    'may': 5,
    'jun': 6,
    'jul': 7,
    'aug': 8,
    'sep': 9,
    'oct': 10,
    'nov': 11,
    'dec': 12,
  };

  final SharedPreferences? _prefs;
  final Map<String, Map<String, HgCookie>> _bySource = {};

  /// Stores cookies from one `Set-Cookie` response header list.
  ///
  /// Returns true when the stored state changed and should be persisted.
  bool capture(String source, Iterable<String> setCookies) {
    final key = source.trim();
    if (key.isEmpty) return false;
    final jar = _bySource.putIfAbsent(key, () => {});
    final now = DateTime.now();
    var changed = false;
    for (final raw in setCookies) {
      final parsed = _parseSetCookie(raw, now);
      if (parsed == null) continue;
      if (parsed.delete) {
        changed = jar.remove(parsed.name) != null || changed;
        continue;
      }
      final cookie = parsed.cookie;
      if (cookie == null || cookie.isExpired(now)) {
        changed = jar.remove(parsed.name) != null || changed;
        continue;
      }
      jar[cookie.name] = cookie;
      changed = true;
    }
    if (jar.isEmpty) _bySource.remove(key);
    return changed;
  }

  String? authTokenFor(String source) {
    final jar = _bySource[source.trim()];
    if (jar == null) return null;
    final cookie = jar['_USER_TOKEN_'];
    if (cookie == null || cookie.isExpired(DateTime.now())) return null;
    return cookie.value;
  }

  bool hasAuthCookie(String source) => authTokenFor(source) != null;

  void setAuthToken(String source, String token) {
    final key = source.trim();
    if (key.isEmpty || token.trim().isEmpty) return;
    _bySource.putIfAbsent(key, () => {})['_USER_TOKEN_'] = HgCookie(
      name: '_USER_TOKEN_',
      value: token.trim(),
    );
  }

  String headerFor(String source) {
    final key = source.trim();
    final jar = _bySource[key];
    if (jar == null || jar.isEmpty) return '';
    final now = DateTime.now();
    jar.removeWhere((_, cookie) => cookie.isExpired(now));
    if (jar.isEmpty) {
      _bySource.remove(key);
      return '';
    }
    return jar.values
        .where((cookie) => cookie.value.isNotEmpty)
        .map((cookie) => '${cookie.name}=${cookie.value}')
        .join('; ');
  }

  void clearSource(String source) {
    _bySource.remove(source.trim());
  }

  void clearAll() => _bySource.clear();

  Future<void> persist() async {
    final prefs = _prefs;
    if (prefs == null) return;
    final now = DateTime.now();
    final encoded = <String, dynamic>{};
    for (final entry in _bySource.entries) {
      final cookies = entry.value.values
          .where((cookie) => !cookie.isExpired(now) && cookie.value.isNotEmpty)
          .map((cookie) => cookie.toJson())
          .toList(growable: false);
      if (cookies.isNotEmpty) encoded[entry.key] = cookies;
    }
    if (encoded.isEmpty) {
      await prefs.remove(_storageKey);
      return;
    }
    await prefs.setString(
      _storageKey,
      jsonEncode({'version': 1, 'cookies': encoded}),
    );
  }

  void _restore() {
    final raw = _prefs?.getString(_storageKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final cookies = decoded['cookies'];
      if (cookies is! Map) return;
      final now = DateTime.now();
      for (final entry in cookies.entries) {
        final source = entry.key.toString().trim();
        final values = entry.value;
        if (source.isEmpty || values is! List) continue;
        final jar = <String, HgCookie>{};
        for (final value in values) {
          final cookie = HgCookie.fromJson(value);
          if (cookie == null || cookie.isExpired(now)) continue;
          jar[cookie.name] = cookie;
        }
        if (jar.isNotEmpty) _bySource[source] = jar;
      }
    } catch (_) {
      // A corrupt local cookie jar must never prevent app startup.
      _bySource.clear();
    }
  }

  static _ParsedCookie? _parseSetCookie(String raw, DateTime now) {
    final parts = raw.split(';');
    if (parts.isEmpty) return null;
    final pair = parts.first;
    final separator = pair.indexOf('=');
    if (separator <= 0) return null;
    final name = pair.substring(0, separator).trim();
    final value = pair.substring(separator + 1).trim();
    if (name.isEmpty) return null;

    int? maxAge;
    DateTime? expiresAt;
    for (final part in parts.skip(1)) {
      final index = part.indexOf('=');
      if (index <= 0) continue;
      final attribute = part.substring(0, index).trim().toLowerCase();
      final attributeValue = part.substring(index + 1).trim();
      if (attribute == 'max-age') {
        maxAge = int.tryParse(attributeValue);
      } else if (attribute == 'expires') {
        expiresAt = _parseHttpDate(attributeValue);
      }
    }
    if (maxAge != null) {
      if (maxAge <= 0) return _ParsedCookie.deleted(name);
      expiresAt = now.add(Duration(seconds: maxAge));
    }
    if (expiresAt != null && !expiresAt.isAfter(now)) {
      return _ParsedCookie.deleted(name);
    }
    if (value.isEmpty) return _ParsedCookie.deleted(name);
    return _ParsedCookie(
      name: name,
      cookie: HgCookie(name: name, value: value, expiresAt: expiresAt),
    );
  }

  static DateTime? _parseHttpDate(String value) {
    // RFC 1123: Wed, 21 Oct 2015 07:28:00 GMT
    final parts = value.trim().split(RegExp(r'\s+'));
    if (parts.length < 5) return null;
    final day = int.tryParse(parts[1]);
    final month = _monthNames[parts[2].toLowerCase()];
    final year = int.tryParse(parts[3]);
    final clock = parts[4].split(':');
    if (day == null || month == null || year == null || clock.length != 3) {
      return null;
    }
    final hour = int.tryParse(clock[0]);
    final minute = int.tryParse(clock[1]);
    final second = int.tryParse(clock[2]);
    if (hour == null || minute == null || second == null) return null;
    return DateTime.utc(year, month, day, hour, minute, second);
  }
}

class _ParsedCookie {
  const _ParsedCookie({required this.name, this.cookie}) : delete = false;

  const _ParsedCookie.deleted(this.name) : cookie = null, delete = true;

  final String name;
  final HgCookie? cookie;
  final bool delete;
}
