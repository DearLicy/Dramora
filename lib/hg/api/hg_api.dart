import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:shared_preferences/shared_preferences.dart';

import 'hg_cookie_store.dart';
import 'hg_persistent_cache.dart';
import 'hg_source_pool.dart';

import '../models/hg_models.dart';

const String kHgDefaultBaseUrl = 'https://huangguoai.com';
const String kHgBootstrapBaseUrl = 'https://thu.oicawahgq.cc';
const String _configuredBaseUrl = String.fromEnvironment('HG_API_BASE');
const String kHgUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

String normalizeHgBaseUrl(String input) {
  var value = input.trim();
  if (value.isEmpty) {
    throw const FormatException('请输入黄果源地址');
  }
  if (!value.contains('://')) value = 'https://$value';
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw const FormatException('地址格式无效，请填写 http(s) 域名');
  }
  if (uri.userInfo.isNotEmpty) {
    throw const FormatException('黄果源地址不能包含账号或密码');
  }
  return uri.origin;
}

String? normalizeHgDiscoveredSource(
  String input, {
  bool trustedManifest = false,
}) {
  var candidate = input.trim();
  if (candidate.isEmpty || candidate.contains('{') || candidate.contains('}')) {
    return null;
  }
  if (!candidate.contains('://')) candidate = 'https://$candidate';
  final uri = Uri.tryParse(candidate);
  if (uri == null || uri.host.isEmpty) return null;
  final host = uri.host.toLowerCase();
  if (_isLocalOrPrivateHost(host)) return null;
  if (host == 'huangguoai.ai' ||
      host == 'hgai16.com' ||
      host.endsWith('.pages.dev')) {
    return null;
  }
  if (host == 'bmikbxhi.cc' ||
      host == 'ixgukkejj.cc' ||
      host == 'fvlelaqt.cc') {
    return null;
  }
  final isKnownContentSource =
      host == 'huangguoai.com' ||
      host.endsWith('.huangguoai.com') ||
      host == 'drleao.cn' ||
      host.endsWith('.drleao.cn') ||
      host.endsWith('.oicawahgq.cc') ||
      host.endsWith('.xxslfswu.cc') ||
      host.endsWith('.bmikbxhi.cc') ||
      host.endsWith('.fvlelaqt.cc') ||
      host.endsWith('.psmvjggyd.cc') ||
      host.endsWith('.ixgukkejj.cc');
  if (!trustedManifest && !isKnownContentSource) return null;
  try {
    return normalizeHgBaseUrl(candidate);
  } catch (_) {
    return null;
  }
}

/// Resolve the official publish.js address arrays without evaluating script.
List<String> parseHgPublisherSources(String text) {
  List<String> array(String name) {
    final body = RegExp(
      r'\b(?:var|let|const)\s+' + name + r'\s*=\s*\[([\s\S]*?)\]',
    ).firstMatch(text)?.group(1);
    if (body == null) return const [];
    return RegExp(r'''['"]([^'"]+)['"]''')
        .allMatches(body.replaceAll(RegExp(r'//[^\n]*'), ''))
        .map((match) => match.group(1)!)
        .toList();
  }

  final result = <String>{};
  for (final root in array('urls').take(12)) {
    for (final subdomain in array('subdomains').take(6)) {
      if (!RegExp(r'^[a-zA-Z0-9-]+$').hasMatch(subdomain)) continue;
      final normalized = normalizeHgDiscoveredSource(
        'https://$subdomain.${root.replaceAll(RegExp(r'/+$'), '')}',
        trustedManifest: true,
      );
      if (normalized != null) result.add(normalized);
    }
  }
  return result.toList();
}

bool _isLocalOrPrivateHost(String host) {
  if (host == 'localhost' ||
      host == '0.0.0.0' ||
      host == '::1' ||
      host.endsWith('.local')) {
    return true;
  }
  final parts = host.split('.');
  if (parts.length != 4 || parts.any((part) => int.tryParse(part) == null)) {
    return false;
  }
  final first = int.parse(parts[0]);
  final second = int.parse(parts[1]);
  return first == 10 ||
      first == 127 ||
      (first == 169 && second == 254) ||
      (first == 172 && second >= 16 && second <= 31) ||
      (first == 192 && second == 168);
}

abstract final class HgRuntimeConfig {
  static String _baseUrl = _configuredBaseUrl.isEmpty
      ? kHgDefaultBaseUrl
      : normalizeHgBaseUrl(_configuredBaseUrl);

  static String get baseUrl => _baseUrl;

  static void setBaseUrl(String value) {
    _baseUrl = normalizeHgBaseUrl(value);
  }
}

String resolveHgApiBaseUrl() => HgRuntimeConfig.baseUrl;

Map<String, String> hgMediaHeadersFor(String baseUrl) => {
  if (!kIsWeb) 'User-Agent': kHgUserAgent,
  if (!kIsWeb) 'Referer': '${normalizeHgBaseUrl(baseUrl)}/',
};

Map<String, String> hgMediaHeaders() =>
    hgMediaHeadersFor(HgRuntimeConfig.baseUrl);

class HgApiException implements Exception {
  const HgApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class HgLoginRequiredException extends HgApiException {
  const HgLoginRequiredException([
    super.message = '请先登录',
    this.confirmed = false,
  ]);

  final bool confirmed;
}

class _HgLoginCredentialsMissing extends HgApiException {
  const _HgLoginCredentialsMissing() : super('当前线路未返回登录凭据，正在尝试其他线路');
}

class HgSourceProbeResult {
  const HgSourceProbeResult({
    required this.baseUrl,
    required this.available,
    this.latency,
    this.error,
  });

  final String baseUrl;
  final bool available;
  final Duration? latency;
  final String? error;
}

class _CacheEntry<T> {
  const _CacheEntry(this.value, this.expiresAt);

  final Future<T> value;
  final DateTime expiresAt;
}

class HgApi {
  HgApi({
    String? baseUrl,
    Dio? dio,
    SharedPreferences? preferences,
    HgSourceRouter? sourceRouter,
  }) : _persistentCache = preferences == null
           ? null
           : HgPersistentCache(preferences),
       _cookieStore = HgCookieStore(preferences),
       _sourceRouter = sourceRouter,
       _fallbackBaseUrl = normalizeHgBaseUrl(
         baseUrl ?? sourceRouter?.baseUrl ?? HgRuntimeConfig.baseUrl,
       ),
       _dio =
           dio ??
           _createDio(
             baseUrl ?? sourceRouter?.baseUrl ?? HgRuntimeConfig.baseUrl,
           ) {
    if (dio == null) HgRuntimeConfig.setBaseUrl(_fallbackBaseUrl);
    // 旧版本曾把短时播放地址持久化 12 小时；启动时清理，避免继续使用过期票据。
    final persistent = _persistentCache;
    if (persistent != null) unawaited(persistent.removePrefix('playback:'));
  }

  final Dio _dio;
  final HgPersistentCache? _persistentCache;
  final HgCookieStore _cookieStore;
  HgSourceRouter? _sourceRouter;
  String _fallbackBaseUrl;
  String? token;

  /// Called after an authenticated request is rejected by the active source.
  void Function()? onAuthenticationExpired;
  Future<bool>? _sessionVerification;
  String? _lastVerifiedAuthenticatedSource;
  final Map<String, _CacheEntry<Map<String, dynamic>>> _rawCache = {};
  final Map<String, Future<Map<String, dynamic>>> _rawRefreshing = {};

  String get baseUrl => _sourceRouter?.baseUrl ?? _fallbackBaseUrl;

  String? get authenticatedSource => _lastVerifiedAuthenticatedSource;

  void bindAuthenticatedSource(String? source) {
    if (source == null || source.trim().isEmpty) {
      _lastVerifiedAuthenticatedSource = null;
      return;
    }
    try {
      final normalized = normalizeHgBaseUrl(source);
      _lastVerifiedAuthenticatedSource = normalized;
      // Older installs persisted only the raw token. Seed the cookie jar with
      // it so authenticated POST routes work after an in-place upgrade too.
      final legacy = token?.trim() ?? '';
      if (legacy.isNotEmpty && !_cookieStore.hasAuthCookie(normalized)) {
        _cookieStore.setAuthToken(normalized, legacy);
        unawaited(_cookieStore.persist());
      }
    } on FormatException {
      _lastVerifiedAuthenticatedSource = null;
    }
  }

  /// Clears both the in-memory token and every persisted source cookie.
  void clearSession() {
    token = null;
    _lastVerifiedAuthenticatedSource = null;
    _cookieStore.clearAll();
    unawaited(_cookieStore.persist());
  }

  void setSourceRouter(HgSourceRouter sourceRouter) {
    _sourceRouter = sourceRouter;
    setBaseUrl(sourceRouter.baseUrl);
  }

  static Future<void> probeBaseUrl(String value) async {
    final normalized = normalizeHgBaseUrl(value);
    final result = await probeSource(normalized);
    if (!result.available) {
      throw HgApiException(result.error ?? '该地址未返回有效的黄果短剧接口');
    }
  }

  static Future<HgSourceProbeResult> probeSource(String value) async {
    final normalized = normalizeHgBaseUrl(value);
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 4),
        sendTimeout: const Duration(seconds: 3),
        headers: {
          'Accept': 'application/json',
          ...hgMediaHeadersFor(normalized),
        },
      ),
    );
    final timer = Stopwatch()..start();
    try {
      // The old edge envelope endpoint has been retired upstream. Probe the
      // real public home route so a browser-visible source is not marked
      // offline just because /api/edge/request returns HTTP 503.
      final response = await dio.get<String>(
        '$normalized/api/home',
        options: Options(
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );
      final body = response.data ?? '';
      dynamic decoded;
      try {
        decoded = jsonDecode(body);
      } on FormatException {
        decoded = null;
      }
      final data = decoded is Map ? decoded['data'] : null;
      final validEnvelope =
          decoded is Map &&
          decoded['status'] == 1 &&
          data is Map &&
          [
            'banners',
            'featured',
            'latest',
            'cate_rec',
          ].any((key) => data[key] is List);
      if ((response.statusCode ?? 0) >= 200 &&
          (response.statusCode ?? 0) < 300 &&
          validEnvelope) {
        return HgSourceProbeResult(
          baseUrl: normalized,
          available: true,
          latency: timer.elapsed,
        );
      }
      return HgSourceProbeResult(
        baseUrl: normalized,
        available: false,
        latency: timer.elapsed,
        error: '接口响应异常（HTTP ${response.statusCode ?? 0}）',
      );
    } on DioException catch (error) {
      return HgSourceProbeResult(
        baseUrl: normalized,
        available: false,
        latency: timer.elapsed,
        error: error.message ?? '连接失败',
      );
    } finally {
      dio.close(force: true);
    }
  }

  void setBaseUrl(String value) {
    final normalized = normalizeHgBaseUrl(value);
    if (_fallbackBaseUrl == normalized) return;
    _fallbackBaseUrl = normalized;
    HgRuntimeConfig.setBaseUrl(normalized);
    _dio.options.baseUrl = normalized;
    if (!kIsWeb) {
      _dio.options.headers['Referer'] = '$normalized/';
    }
  }

  Future<Map<String, dynamic>> _cachedData(
    String key,
    Duration ttl,
    Future<dynamic> Function() load,
  ) async {
    final now = DateTime.now();
    final memory = _rawCache[key];
    if (memory != null && memory.expiresAt.isAfter(now)) {
      return memory.value;
    }

    final persisted = await _persistentCache?.read(key);
    if (persisted != null) {
      final expiresAt = persisted.expiresAt;
      if (expiresAt == null || expiresAt.isAfter(now)) {
        final value = Future<Map<String, dynamic>>.value(persisted.data);
        _rawCache[key] = _CacheEntry(value, expiresAt ?? now.add(ttl));
        return persisted.data;
      }
      unawaited(
        _refreshData(key, ttl, load).then<void>((_) {}, onError: (Object _) {}),
      );
      return persisted.data;
    }
    return _refreshData(key, ttl, load);
  }

  Future<Map<String, dynamic>> _refreshData(
    String key,
    Duration ttl,
    Future<dynamic> Function() load,
  ) {
    final active = _rawRefreshing[key];
    if (active != null) return active;
    late final Future<Map<String, dynamic>> future;
    future =
        () async {
          final data = asMap(await load());
          _rawCache[key] = _CacheEntry(
            Future<Map<String, dynamic>>.value(data),
            DateTime.now().add(ttl),
          );
          await _persistentCache?.write(key, data, ttl);
          return data;
        }().whenComplete(() {
          // Share the cleanup future itself so a failed refresh reaches only its
          // callers, not a second future that nobody handles.
          if (identical(_rawRefreshing[key], future)) {
            _rawRefreshing.remove(key);
          }
        });
    _rawRefreshing[key] = future;
    return future;
  }

  void _invalidateData(String key) {
    _rawCache.remove(key);
    final persistent = _persistentCache;
    if (persistent != null) unawaited(persistent.remove(key));
  }

  void _invalidateDataPrefix(String prefix) {
    final keys = _rawCache.keys.where((key) => key.startsWith(prefix)).toList();
    for (final key in keys) {
      _rawCache.remove(key);
    }
    final persistent = _persistentCache;
    if (persistent != null) unawaited(persistent.removePrefix(prefix));
  }

  Future<int> cacheSizeBytes() async =>
      await _persistentCache?.sizeBytes() ?? 0;

  Future<void> clearContentCache() async {
    _rawCache.clear();
    _rawRefreshing.clear();
    await _persistentCache?.clearContent();
  }

  static Dio _createDio(String baseUrl) {
    HgRuntimeConfig.setBaseUrl(baseUrl);
    return Dio(
      BaseOptions(
        baseUrl: HgRuntimeConfig.baseUrl,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 25),
        sendTimeout: const Duration(seconds: 15),
        headers: {'Accept': 'application/json', ...hgMediaHeaders()},
      ),
    );
  }

  Future<({String token, HgUser user})> login(
    String username,
    String password,
  ) => _loginRequest('/api/account/loginByPassword', {
    'username': username,
    'password': password,
  });

  Future<({String token, HgUser user})> register(
    String username,
    String password, {
    String email = '',
  }) {
    final body = <String, dynamic>{
      'username': username,
      'password': password,
      'confirm_password': password,
    };
    if (email.trim().isNotEmpty) body['email'] = email.trim();
    return _loginRequest('/api/account/registerByPassword', body);
  }

  Future<({String token, HgUser user})> _loginRequest(
    String path,
    Map<String, dynamic> body,
  ) async {
    final encodedBody = base64Encode(utf8.encode(jsonEncode(body)));
    final envelope = <String, dynamic>{
      'method': 'POST',
      'path': path,
      'body': encodedBody,
      'content_type': 'application/json',
    };
    final sources = _candidateSources(
      authenticated: false,
      allowFallback: true,
    );
    Object? lastError;
    for (final source in sources) {
      final stopwatch = Stopwatch()..start();
      try {
        final raw = await _requestOnSource(
          source,
          envelope,
          allowTransportRetry: false,
        );
        final session = _sessionFromData(asMap(raw), source);
        await _cookieStore.persist();
        await _sourceRouter?.recordSuccess(
          source,
          stopwatch.elapsed,
          promote: false,
        );
        _lastVerifiedAuthenticatedSource = source;
        return session;
      } on _HgLoginCredentialsMissing catch (error) {
        lastError = error;
        // Some edges answer the login call but do not issue a session cookie.
        // Continue to the next ranked source instead of pretending to be in.
      } on DioException catch (error) {
        lastError = error;
        await _sourceRouter?.recordFailure(source);
        // A login is still a write. Do not resend it to another edge after a
        // transport failure; only continue when the edge answered successfully
        // but failed to issue any session credential.
        break;
      } on HgApiException catch (error) {
        lastError = error;
        if (error.statusCode != null && error.statusCode! >= 500) {
          await _sourceRouter?.recordFailure(source);
          break;
        }
        rethrow;
      }
    }
    if (lastError is _HgLoginCredentialsMissing) {
      if (kIsWeb) {
        throw const HgApiException('网页预览暂不支持账号登录，请使用客户端安装包');
      }
      throw const HgApiException('当前线路未返回登录凭据，请切换数据源后重试');
    }
    if (lastError is HgApiException) throw lastError;
    if (lastError is DioException) {
      throw HgApiException(_networkMessage(lastError));
    }
    throw const HgApiException('登录失败，请检查网络');
  }

  Future<void> logout() async {
    final source = _lastVerifiedAuthenticatedSource ?? baseUrl;
    final hasSession =
        (token?.isNotEmpty ?? false) || _cookieStore.hasAuthCookie(source);
    if (!hasSession) return;
    try {
      await _request('POST', '/api/account/logout');
    } catch (_) {
      // 本地会话仍需清理，服务端退出失败不阻塞用户。
    }
    _cookieStore.clearSource(source);
    unawaited(_cookieStore.persist());
    token = null;
    _lastVerifiedAuthenticatedSource = null;
  }

  Future<HgUser> updateProfile({
    required String nickname,
    required String sign,
    required String avatarColor,
  }) async {
    return HgUser.fromJson(
      asMap(
        await _request(
          'PATCH',
          '/api/account/profile',
          body: {
            'nickname': nickname,
            'sign': sign,
            'avatar_color': avatarColor,
          },
        ),
      ),
    );
  }

  Future<HgUser> me() async {
    return HgUser.fromJson(asMap(await _request('GET', '/api/account/me')));
  }

  Future<HgPage<HgVideoCard>> feed({
    int page = 1,
    int size = 20,
    String sort = '',
  }) => _feed(page: page, size: size, sort: sort);

  Future<HgPage<HgVideoCard>> refreshFeed({
    int page = 1,
    int size = 20,
    String sort = '',
  }) => _feed(page: page, size: size, sort: sort, refresh: true);

  Future<HgPage<HgVideoCard>> _feed({
    required int page,
    required int size,
    required String sort,
    bool refresh = false,
  }) async {
    final sortQuery = sort.isEmpty
        ? ''
        : '&sort=${Uri.encodeQueryComponent(sort)}';
    final key = 'feed:$page:$size:$sort';
    final read = refresh ? _refreshData : _cachedData;
    final data = await read(
      key,
      const Duration(hours: 12),
      () => _request('GET', '/api/videos?page=$page&size=$size$sortQuery'),
    );
    return HgPage.fromJson(data, HgVideoCard.fromJson);
  }

  Future<HgHomeData> home() => _home();

  Future<HgHomeData> refreshHome() => _home(refresh: true);

  Future<HgHomeData> _home({bool refresh = false}) async {
    final read = refresh ? _refreshData : _cachedData;
    final data = await read(
      'home:overview',
      const Duration(minutes: 30),
      () => _request('GET', '/api/home'),
    );
    return HgHomeData.fromJson(data);
  }

  Future<List<HgVideoCard>> homeRecommendations({int size = 20}) async {
    return (await homeRecommendationsPage(size: size)).items;
  }

  Future<HgPage<HgVideoCard>> homeRecommendationsPage({
    int page = 1,
    int size = 20,
  }) async {
    final data = await _cachedData(
      'home:recommends:$page:$size',
      const Duration(hours: 12),
      () => _request('GET', '/api/home/recommends?page=$page&size=$size'),
    );
    final rawItems = data['items'];
    final items = rawItems is List
        ? rawItems
              .whereType<Map>()
              .map(
                (item) => HgVideoCard.fromJson(Map<String, dynamic>.from(item)),
              )
              .where((item) => item.id > 0)
              .toList(growable: false)
        : const <HgVideoCard>[];
    final currentPage = asInt(data['page'], fallback: page);
    final pageSize = asInt(data['size'], fallback: size);
    final total = asInt(data['total']);
    final pages = pageSize <= 0 ? 1 : (total / pageSize).ceil().clamp(1, 9999);
    return HgPage(
      items: items,
      pagination: HgPagination(
        page: currentPage,
        pages: pages,
        size: pageSize,
        total: total,
      ),
    );
  }

  Future<List<HgVideoCategory>> videoCategories() async {
    final data = await _cachedData(
      'video:categories',
      const Duration(hours: 24),
      () => _request('GET', '/api/site/categories/video'),
    );
    final items = data['items'];
    if (items is! List) return const [];
    return items
        .whereType<Map>()
        .map(
          (item) => HgVideoCategory.fromJson(Map<String, dynamic>.from(item)),
        )
        .where((item) => item.route.isNotEmpty)
        .toList(growable: false);
  }

  Future<HgTagDirectory> tagDirectory() async {
    final data = await _cachedData(
      'video:tags',
      const Duration(hours: 12),
      () => _request('GET', '/api/tags'),
    );
    return HgTagDirectory.fromJson(data);
  }

  Future<HgPage<HgVideoCard>> videosByTag(
    String tag, {
    int page = 1,
    int size = 20,
  }) async {
    final encoded = Uri.encodeComponent(tag.trim());
    final data = await _cachedData(
      'video:tag:$encoded:$page:$size',
      const Duration(hours: 12),
      () => _request('GET', '/api/videos/tag/$encoded?page=$page&size=$size'),
    );
    return HgPage.fromJson(data, HgVideoCard.fromJson);
  }

  Future<HgPage<HgVideoCard>> category(
    String category, {
    int page = 1,
    int size = 20,
    String sort = '',
  }) async {
    final encoded = Uri.encodeComponent(category);
    final sortQuery = sort.isEmpty
        ? ''
        : '&sort=${Uri.encodeQueryComponent(sort)}';
    final key = 'category:$encoded:$page:$size:$sort';
    final data = await _cachedData(
      key,
      const Duration(hours: 12),
      () => _request(
        'GET',
        '/api/videos/category/$encoded?page=$page&size=$size$sortQuery',
      ),
    );
    return HgPage.fromJson(data, HgVideoCard.fromJson);
  }

  Future<List<HgRankItem>> rank(String kind) => _rank(kind);

  // An explicit refresh bypasses valid cached data without discarding it if
  // the network is unavailable.
  Future<List<HgRankItem>> refreshRank(String kind) =>
      _rank(kind, refresh: true);

  Future<List<HgRankItem>> _rank(String kind, {bool refresh = false}) async {
    final safeKind = switch (kind) {
      'recommend' => 'recommend',
      'potential' => 'potential',
      _ => 'hot',
    };
    final read = refresh ? _refreshData : _cachedData;
    final data = await read(
      'rank:$safeKind',
      const Duration(minutes: 10),
      () => _request('GET', '/api/ranks/$safeKind'),
    );
    final items = data['items'];
    if (items is! List) return const <HgRankItem>[];
    return items
        .whereType<Map>()
        .map((item) => HgRankItem.fromJson(Map<String, dynamic>.from(item)))
        .toList(growable: false);
  }

  Future<List<String>> hotSearchWords() async {
    final data = await _cachedData(
      'search:hot:words',
      const Duration(hours: 6),
      () => _request('GET', '/api/search/hot'),
    );
    final items = data['items'];
    if (items is! List) return const [];
    return items
        .whereType<Map>()
        .map((item) => asText(item['word'] ?? item['name']))
        .where((word) => word.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<String>> hotSearchTags() async {
    final data = await _cachedData(
      'search:hot:tags',
      const Duration(hours: 6),
      () => _request('GET', '/api/search/tags/hot'),
    );
    final items = data['items'];
    if (items is! List) return const [];
    return items
        .whereType<Map>()
        .map((item) => asText(item['name'] ?? item['word']))
        .where((word) => word.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<String>> searchSuggestions(String keyword) async {
    final q = Uri.encodeQueryComponent(keyword.trim());
    if (q.isEmpty) return const [];
    final data = asMap(await _request('GET', '/api/search/suggest?q=$q'));
    for (final key in const ['items', 'phrases', 'tags', 'content']) {
      final values = data[key];
      if (values is List) {
        final words = values
            .map(asText)
            .where((word) => word.isNotEmpty)
            .toList();
        if (words.isNotEmpty) return words;
      }
    }
    return const [];
  }

  Future<HgPage<HgVideoCard>> search(
    String keyword, {
    int page = 1,
    int size = 20,
  }) async {
    final q = Uri.encodeQueryComponent(keyword.trim());
    final data = await _request(
      'GET',
      '/api/search?q=$q&page=$page&size=$size',
    );
    return HgPage.fromJson(asMap(data), HgVideoCard.fromJson);
  }

  Future<HgPage<HgPost>> posts({int page = 1, int size = 20}) async {
    final data = await _cachedData(
      'posts:all:$page:$size',
      const Duration(hours: 12),
      () => _request('GET', '/api/posts?page=$page&size=$size'),
    );
    return HgPage.fromJson(data, HgPost.fromJson);
  }

  Future<HgPage<HgPost>> postsByCategory(
    String route, {
    int page = 1,
    int size = 20,
  }) async {
    final encoded = Uri.encodeComponent(route);
    final data = await _cachedData(
      'posts:category:$encoded:$page:$size',
      const Duration(hours: 12),
      () =>
          _request('GET', '/api/posts/category/$encoded?page=$page&size=$size'),
    );
    return HgPage.fromJson(data, HgPost.fromJson);
  }

  Future<HgPage<HgPost>> postsByTag(
    String tag, {
    int page = 1,
    int size = 20,
  }) async {
    final encoded = Uri.encodeComponent(tag);
    final data = await _cachedData(
      'posts:tag:$encoded:$page:$size',
      const Duration(hours: 12),
      () => _request('GET', '/api/posts/tag/$encoded?page=$page&size=$size'),
    );
    return HgPage.fromJson(data, HgPost.fromJson);
  }

  Future<HgPostDetail> post(int id) async {
    final data = await _cachedData(
      'post:$id',
      const Duration(hours: 24),
      () => _request('GET', '/api/posts/$id'),
    );
    return HgPostDetail.fromJson(data);
  }

  Future<HgPostAdjacent> postAdjacent(int id) async {
    return HgPostAdjacent.fromJson(
      asMap(await _request('GET', '/api/posts/$id/adjacent')),
    );
  }

  Future<HgPage<HgPost>> postRelated(
    int id, {
    int page = 1,
    int size = 12,
  }) async {
    final data = await _request(
      'GET',
      '/api/posts/$id/related?page=$page&size=$size',
    );
    return HgPage.fromJson(asMap(data), HgPost.fromJson);
  }

  Future<HgPostPlayback> postPlayback(int id) async {
    final data = await _cachedData(
      'post-playback:$id',
      const Duration(hours: 12),
      () => _request(
        'POST',
        '/api/posts/$id/playback',
        body: const <String, dynamic>{},
      ),
    );
    return HgPostPlayback.fromJson(data);
  }

  Future<HgCommentPage> postComments(
    int id, {
    int page = 1,
    int size = 30,
  }) async {
    final data = await _cachedData(
      'post-comments:$id:$page:$size',
      const Duration(minutes: 3),
      () => _request('GET', '/api/posts/$id/comments?page=$page&size=$size'),
    );
    return HgCommentPage.fromJson(data);
  }

  Future<void> sendPostComment(int id, String text) async {
    await _request('POST', '/api/posts/$id/comments', body: {'text': text});
    _invalidateDataPrefix('post-comments:$id:');
  }

  Future<void> likePostComment(int postId, int commentId, bool on) async {
    await _request(
      on ? 'POST' : 'DELETE',
      '/api/posts/$postId/comments/$commentId/like',
    );
    _invalidateDataPrefix('post-comments:$postId:');
  }

  Future<void> likePost(int id, bool on) async {
    await _request(on ? 'POST' : 'DELETE', '/api/posts/$id/like');
    _invalidateData('post:$id');
  }

  Future<void> collectPost(int id, bool on) async {
    await _request(on ? 'POST' : 'DELETE', '/api/posts/$id/collect');
    _invalidateData('post:$id');
  }

  Future<HgPage<HgTopic>> topics({int page = 1, int size = 12}) =>
      _topics(page, size);

  Future<HgPage<HgTopic>> refreshTopics({int page = 1, int size = 12}) =>
      _topics(page, size, refresh: true);

  Future<HgPage<HgTopic>> _topics(
    int page,
    int size, {
    bool refresh = false,
  }) async {
    final read = refresh ? _refreshData : _cachedData;
    final data = await read(
      'topics:$page:$size',
      const Duration(hours: 24),
      () => _request('GET', '/api/topics?page=$page&size=$size'),
    );
    return HgPage.fromJson(data, HgTopic.fromJson);
  }

  Future<HgTopicDetail> topic(
    String slug, {
    int page = 1,
    int size = 20,
  }) async {
    final encoded = Uri.encodeComponent(slug);
    final data = await _cachedData(
      'topic:$encoded:$page:$size',
      const Duration(hours: 24),
      () => _request('GET', '/api/topics/$encoded?page=$page&size=$size'),
    );
    return HgTopicDetail.fromJson(data);
  }

  Future<HgVideoDetail> video(int id) => _video(id);

  Future<HgVideoDetail> refreshVideo(int id) => _video(id, refresh: true);

  Future<HgVideoDetail> _video(int id, {bool refresh = false}) async {
    final read = refresh ? _refreshData : _cachedData;
    final data = await read(
      'video:$id',
      const Duration(hours: 24),
      () => _request('GET', '/api/videos/$id'),
    );
    return HgVideoDetail.fromJson(data);
  }

  Future<HgPlayInfo> playback(int videoId, int episode) async {
    // 播放地址含 CDN 临时鉴权参数，不能写入 12 小时持久化缓存；
    // 切集/重试时始终获取新的播放票据，避免旧 URL 触发 Source error。
    final data = asMap(
      await _request(
        'POST',
        '/api/videos/$videoId/episodes/$episode/playback',
        body: const <String, dynamic>{},
      ),
    );
    final info = HgPlayInfo.fromJson(data, videoId: videoId, episode: episode);
    if (info.videoUrl.isEmpty) {
      throw const HgApiException('暂无播放地址，请稍后再试');
    }
    return info;
  }

  Future<HgCommentPage> comments(
    int videoId,
    int episode, {
    int page = 1,
    int size = 20,
  }) async {
    final data = await _cachedData(
      'comments:$videoId:$episode:$page:$size',
      const Duration(minutes: 3),
      () => _request(
        'GET',
        '/api/videos/$videoId/comments?ep=$episode&page=$page&size=$size',
      ),
    );
    return HgCommentPage.fromJson(data);
  }

  void warmStartup() {
    unawaited(_warmStartup());
  }

  Future<void> _warmStartup() async {
    try {
      await Future<void>.delayed(const Duration(milliseconds: 220));
      late HgPage<HgVideoCard> feedPage;
      await Future.wait([
        home().then<void>((_) {}),
        feed(size: 24).then((value) => feedPage = value),
      ]);

      // 首屏先完成图片解码与滚动输入，再启动低优先级的专题/文章/详情预热。
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      HgPage<HgTopic>? topicPage;
      HgPage<HgPost>? postPage;
      HgPage<HgVideoCard>? newest;
      HgPage<HgVideoCard>? drama;
      HgPage<HgVideoCard>? manju;
      await _runWarmBatch([
        () async => topicPage = await topics(size: 30),
        () async => postPage = await posts(size: 24),
        () async => videoCategories(),
        () async => tagDirectory(),
        () async => newest = await feed(size: 12, sort: 'new'),
        () async => rank('hot'),
        () async => rank('recommend'),
        () async => rank('potential'),
        () async => drama = await category('ai-duanju', size: 30, sort: 'new'),
        () async => manju = await category('ai-manju', size: 30, sort: 'new'),
        () async => postsByCategory('remen-chigua', size: 24),
        () async => postsByTag('黄果原创', size: 24),
        () async => homeRecommendationsPage(size: 20),
        () async => hotSearchWords(),
        () async => hotSearchTags(),
      ]);
      await prefetchVideoDetails(
        [
          ...feedPage.items.take(6),
          ...?newest?.items.take(6),
          ...?drama?.items.take(4),
          ...?manju?.items.take(4),
        ].map((item) => item.id),
      );
      await _prefetchPostDetails(
        (postPage?.items ?? const <HgPost>[]).take(3).map((item) => item.id),
      );
      await _prefetchTopicDetails(
        (topicPage?.items ?? const <HgTopic>[])
            .take(3)
            .map((item) => item.slug),
      );
      // 启动阶段只预热元数据，不在用户尚未进入播放器时预取 HLS 分片。
    } catch (_) {
      // 启动预热失败不影响正常浏览。
    }
  }

  Future<void> _runWarmBatch(List<Future<void> Function()> tasks) async {
    for (var index = 0; index < tasks.length; index += 3) {
      await Future.wait(
        tasks.skip(index).take(3).map((task) async {
          try {
            await task();
          } catch (_) {
            // One unavailable rail must not prevent the remaining startup cache.
          }
        }),
      );
    }
  }

  Future<void> _prefetchPostDetails(Iterable<int> ids) async {
    final queue = ids.toSet().toList(growable: false);
    for (var index = 0; index < queue.length; index += 3) {
      await Future.wait(
        queue
            .skip(index)
            .take(3)
            .map((id) => post(id).then<void>((_) {}, onError: (Object _) {})),
      );
    }
  }

  Future<void> _prefetchTopicDetails(Iterable<String> slugs) async {
    final queue = slugs.where((slug) => slug.isNotEmpty).toSet().toList();
    for (var index = 0; index < queue.length; index += 2) {
      await Future.wait(
        queue
            .skip(index)
            .take(2)
            .map(
              (slug) => topic(slug).then<void>((_) {}, onError: (Object _) {}),
            ),
      );
    }
  }

  Future<void> prefetchVideoDetails(Iterable<int> ids, {int limit = 6}) async {
    final queue = ids.take(limit).toSet().toList(growable: false);
    for (var index = 0; index < queue.length; index += 3) {
      final chunk = queue.skip(index).take(3);
      await Future.wait(
        chunk.map((id) => video(id).then<void>((_) {}, onError: (Object _) {})),
      );
    }
  }

  Future<void> prefetchPlaybackAround(
    HgVideoDetail detail,
    int currentEpisode,
  ) async {
    // 播放地址是短时票据，提前获取并缓存反而会让邻近集拿到过期地址。
    // 真正的邻近集预初始化由播放器的 PageView.prepare 完成。
    await prefetchVideoDetails([detail.id], limit: 1);
  }

  Future<void> prefetchDrama(int videoId, {int episode = 1}) async {
    try {
      final detail = await video(videoId);
      await prefetchPlaybackAround(detail, episode);
    } catch (_) {
      // 预加载失败不阻塞主流程。
    }
  }

  Future<void> likeComment(int videoId, int commentId, bool on) async {
    await _request(
      on ? 'POST' : 'DELETE',
      '/api/videos/$videoId/comments/$commentId/like',
    );
    _invalidateDataPrefix('comments:$videoId:');
  }

  Future<HgCommentPage> commentReplies(
    int videoId,
    int commentId, {
    int page = 1,
    int size = 20,
  }) async {
    final data = await _request(
      'GET',
      '/api/videos/$videoId/comments/$commentId/replies?page=$page&size=$size',
    );
    return HgCommentPage.fromJson(asMap(data));
  }

  Future<void> sendComment(
    int videoId,
    int episode,
    String text, {
    int? replyId,
  }) async {
    final path = replyId == null || replyId <= 0
        ? '/api/videos/$videoId/comments?ep=$episode'
        : '/api/videos/$videoId/comments';
    await _request(
      'POST',
      path,
      body: {
        'text': text,
        if (replyId != null && replyId > 0) 'reply_id': replyId,
      },
    );
    _invalidateDataPrefix('comments:$videoId:$episode:');
  }

  Future<void> like(int videoId, int episode, bool on) async {
    await _request(
      on ? 'POST' : 'DELETE',
      '/api/videos/$videoId/like?ep=$episode',
    );
  }

  Future<void> collect(int videoId, bool on) async {
    await _request(on ? 'POST' : 'DELETE', '/api/videos/$videoId/collect');
  }

  Future<void> follow(int userId, bool on) async {
    await _request(on ? 'POST' : 'DELETE', '/api/users/$userId/follow');
  }

  Future<HgUser> user(int userId) async {
    return HgUser.fromJson(asMap(await _request('GET', '/api/users/$userId')));
  }

  Future<HgPage<HgVideoCard>> videosByUser(
    int userId, {
    int page = 1,
    int size = 20,
  }) async {
    final data = await _request(
      'GET',
      '/api/videos/user/$userId?page=$page&size=$size',
    );
    return HgPage.fromJson(asMap(data), HgVideoCard.fromJson);
  }

  Future<HgUserStats> userStats(int userId) async {
    return HgUserStats.fromJson(
      asMap(await _request('GET', '/api/users/$userId/stats')),
    );
  }

  Future<HgPage<HgAuthor>> myFollows({int page = 1, int size = 30}) async {
    final data = await _request(
      'GET',
      '/api/users/me/follows?page=$page&size=$size',
    );
    return HgPage.fromJson(asMap(data), HgAuthor.fromJson);
  }

  Future<HgPage<HgAuthor>> myFollowers({int page = 1, int size = 30}) async {
    final paths = [
      '/api/users/me/followers?page=$page&size=$size',
      '/api/users/me/follows?type=followers&page=$page&size=$size',
      '/api/users/me/follows?relation=followers&page=$page&size=$size',
    ];
    Object? lastError;
    for (final path in paths) {
      try {
        final data = await _request('GET', path);
        final pageData = asMap(data);
        if (pageData['items'] is List) {
          return HgPage.fromJson(pageData, HgAuthor.fromJson);
        }
        lastError = const HgApiException('粉丝列表接口格式不兼容');
      } on HgLoginRequiredException {
        rethrow;
      } catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? const HgApiException('粉丝列表暂不可用');
  }

  Future<HgPage<HgUserMessage>> myMessages({
    int page = 1,
    int size = 30,
  }) async {
    final data = await _request(
      'GET',
      '/api/users/me/messages?page=$page&size=$size',
    );
    return HgPage.fromJson(asMap(data), HgUserMessage.fromJson);
  }

  Future<int> unreadMessageCount() async {
    final data = await _request('GET', '/api/users/me/messages/unread-count');
    if (data is num) return data.round();
    if (data is String) return int.tryParse(data) ?? 0;
    final map = asMap(data);
    return asInt(
      map['count'] ?? map['unread'] ?? map['unread_count'] ?? map['total'],
    );
  }

  Future<void> markMessageRead(int messageId) async {
    await _request('POST', '/api/users/me/messages/$messageId/read');
  }

  Future<void> markAllMessagesRead() async {
    await _request('POST', '/api/users/me/messages/read-all');
  }

  Future<void> deleteMessage(int messageId) async {
    await _request('DELETE', '/api/users/me/messages/$messageId');
  }

  Future<HgPage<HgPlaylistItem>> myCollects({
    int page = 1,
    int size = 20,
  }) async {
    final data = await _request(
      'GET',
      '/api/users/me/collects?page=$page&size=$size',
    );
    return HgPage.fromJson(asMap(data), HgPlaylistItem.fromJson);
  }

  Future<HgPage<HgPlaylistItem>> myLikes({int page = 1, int size = 20}) async {
    final data = await _request(
      'GET',
      '/api/users/me/likes?page=$page&size=$size',
    );
    return HgPage.fromJson(asMap(data), HgPlaylistItem.fromJson);
  }

  Future<HgPage<HgPlaylistItem>> myHistory({
    int page = 1,
    int size = 20,
  }) async {
    final data = await _request(
      'GET',
      '/api/users/me/history?page=$page&size=$size',
    );
    return HgPage.fromJson(asMap(data), HgPlaylistItem.fromJson);
  }

  static const _sourceResolvers = [
    'https://huangguoai.com',
    'https://huangguoai.ai',
    'https://hgai16.com',
    'https://huangguoai.pages.dev',
    'https://huang-guo.pages.dev',
  ];

  static const _githubSourceManifestUrl = String.fromEnvironment(
    'HG_GITHUB_SOURCE_MANIFEST_URL',
    defaultValue:
        'https://api.github.com/repos/DearLicy/dramora/contents/assets/data/source_manifest.json?ref=main',
  );

  static const _githubSourceManifestMirrors = [
    'https://cdn.jsdelivr.net/gh/DearLicy/dramora@main/assets/data/source_manifest.json',
    'https://raw.githubusercontent.com/DearLicy/dramora/main/assets/data/source_manifest.json',
  ];

  static Future<List<String>> discoverSources({
    void Function(Map manifest)? onManifest,
    Iterable<String> seeds = const [],
  }) async {
    final found = <String>{...seeds};
    final publisherSources = <String>{};
    final trustedManifestSources = <String>{};
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 4),
        headers: {'Accept': '*/*', ...hgMediaHeaders()},
      ),
    );

    Future<void> addPayload(String base, String path) async {
      try {
        final response = await dio.get<String>(
          '$base$path',
          options: Options(responseType: ResponseType.plain),
        );
        final body = response.data ?? '';
        if (body.isEmpty) return;
        if (path.endsWith('publish.js')) {
          _collectSourceText(body, found);
          publisherSources.addAll(parseHgPublisherSources(body));
          return;
        }
        dynamic decoded;
        try {
          decoded = jsonDecode(body);
        } catch (_) {
          // 发布页可能是 HTML，继续从文本中提取地址。
        }
        _collectSourceJson(decoded, found);
        _collectSourceText(body, found);
      } catch (_) {
        // 单个发布页不可用不影响其他线路。
      }
    }

    Future<void> probeResolver(String resolver) async {
      await Future.wait([
        addPayload(resolver, '/api/site/entries'),
        addPayload(resolver, '/api/site/go-home'),
        addPayload(resolver, '/publish.js'),
      ]);
    }

    final publishers = Future.wait(_sourceResolvers.map(probeResolver));
    for (final manifestUrl in <String>[
      _githubSourceManifestUrl,
      ..._githubSourceManifestMirrors,
    ]) {
      try {
        final response = await dio.get<String>(
          manifestUrl,
          options: Options(
            responseType: ResponseType.plain,
            headers: {
              'Accept': manifestUrl.contains('api.github.com')
                  ? 'application/vnd.github.raw+json'
                  : '*/*',
            },
          ),
        );
        final body = response.data?.trim() ?? '';
        if (body.isEmpty) continue;
        dynamic decoded;
        try {
          decoded = jsonDecode(body);
        } on FormatException {
          decoded = null;
        }
        if (decoded is Map && decoded['content'] is String) {
          final encoding = asText(decoded['encoding']).toLowerCase();
          if (encoding == 'base64') {
            try {
              final encoded = (decoded['content'] as String).replaceAll(
                RegExp(r'\s+'),
                '',
              );
              decoded = jsonDecode(utf8.decode(base64Decode(encoded)));
            } on FormatException {
              decoded = null;
            }
          }
        }
        if (decoded is Map && decoded['sources'] is List) {
          final sources = (decoded['sources'] as List)
              .whereType<String>()
              .map((source) => source.trim())
              .where((source) => source.isNotEmpty)
              .toList(growable: false);
          if (sources.isNotEmpty) {
            trustedManifestSources.addAll(sources);
            onManifest?.call(decoded);
            break;
          }
        } else if (!manifestUrl.contains('api.github.com')) {
          // Some static mirrors may serve a bare JSON manifest without a wrapper.
          continue;
        }
      } catch (_) {
        // GitHub Raw 不可达时继续尝试 jsDelivr；两者都失败仍保留官方发布页与内置源。
      }
    }
    await publishers;
    dio.close();
    final result = <String>[];
    for (final value in trustedManifestSources) {
      final normalized = normalizeHgDiscoveredSource(
        value,
        trustedManifest: true,
      );
      if (normalized != null && !result.contains(normalized)) {
        result.add(normalized);
      }
    }
    for (final value in {...found, ...publisherSources}) {
      final normalized = normalizeHgDiscoveredSource(
        value,
        trustedManifest: publisherSources.contains(value),
      );
      if (normalized != null && !result.contains(normalized)) {
        result.add(normalized);
      }
    }
    return result;
  }

  static void _collectSourceJson(dynamic value, Set<String> found) {
    if (value is Map) {
      for (final entry in value.entries) {
        final key = entry.key.toString().toLowerCase();
        if (key == 'url' || key == 'domain' || key == 'home') {
          final candidate = entry.value?.toString() ?? '';
          if (candidate.isNotEmpty) found.add(candidate);
        }
        _collectSourceJson(entry.value, found);
      }
    } else if (value is List) {
      for (final item in value) {
        _collectSourceJson(item, found);
      }
    }
  }

  static void _collectSourceText(String text, Set<String> found) {
    final urlPattern = RegExp(r'https?://[a-zA-Z0-9.-]+(?::\d+)?');
    for (final match in urlPattern.allMatches(text)) {
      found.add(match.group(0)!);
    }
    final quotedDomainPattern = RegExp(
      r"'([a-zA-Z0-9-]+\.[a-zA-Z0-9.-]+)(?:/[^']*)?'",
    );
    for (final match in quotedDomainPattern.allMatches(text)) {
      found.add(match.group(1)!);
    }
  }

  Future<dynamic> _request(String method, String path, {Object? body}) async {
    final encodedBody = body == null
        ? ''
        : base64Encode(utf8.encode(jsonEncode(body)));
    final envelope = <String, dynamic>{
      'method': method.toUpperCase(),
      'path': path,
      'body': encodedBody,
      'content_type': body == null ? '' : 'application/json',
    };
    final isReadOnly = method.toUpperCase() == 'GET';
    final hasSession =
        (token?.trim().isNotEmpty ?? false) ||
        _cookieStore.hasAuthCookie(_lastVerifiedAuthenticatedSource ?? baseUrl);
    final authenticated = hasSession && !_isLoginOrRegistrationPath(path);
    // The session cookie is issued by the source that accepted the login. Keep
    // that source first for authenticated calls so a healthy-but-different edge
    // cannot invalidate a valid local session.
    final sources = _candidateSources(
      authenticated: authenticated,
      allowFallback: isReadOnly,
    );
    Object? lastError;

    for (final source in sources) {
      final stopwatch = Stopwatch()..start();
      try {
        final result = await _requestOnSource(
          source,
          envelope,
          allowTransportRetry: isReadOnly,
        );
        await _sourceRouter?.recordSuccess(
          source,
          stopwatch.elapsed,
          promote: isReadOnly,
        );
        if (authenticated) {
          _lastVerifiedAuthenticatedSource = source;
        }
        if (_sourceRouter == null && source != _fallbackBaseUrl) {
          setBaseUrl(source);
        }
        return result;
      } on DioException catch (error) {
        lastError = error;
        await _sourceRouter?.recordFailure(source);
        if (!isReadOnly || !_isRetryable(error)) break;
      } on HgLoginRequiredException {
        final tokenAtRequest = token;
        if (tokenAtRequest == null ||
            tokenAtRequest.isEmpty ||
            _isLoginOrRegistrationPath(path)) {
          rethrow;
        }
        // A fallback edge can have a different session cookie/token state.
        // Never clear a locally valid session because a secondary edge
        // rejected the request while the issuing edge was unreachable.
        if (authenticated &&
            _lastVerifiedAuthenticatedSource != null &&
            source != _lastVerifiedAuthenticatedSource) {
          throw const HgLoginRequiredException('当前线路登录校验异常，请稍后重试', false);
        }
        final confirmed = await _confirmSessionInvalid(tokenAtRequest);
        if (confirmed) onAuthenticationExpired?.call();
        throw HgLoginRequiredException(
          confirmed ? '登录状态已失效，请重新登录' : '当前线路登录校验异常，请稍后重试',
          confirmed,
        );
      } on HgApiException catch (error) {
        lastError = error;
        final retryable =
            isReadOnly && error.statusCode != null && error.statusCode! >= 500;
        if (!retryable) rethrow;
        await _sourceRouter?.recordFailure(source);
      }
    }

    if (lastError is HgApiException) throw lastError;
    if (lastError is DioException) {
      throw HgApiException(_networkMessage(lastError));
    }
    throw const HgApiException('请求失败，请检查网络');
  }

  Future<dynamic> _requestOnSource(
    String source,
    Map<String, dynamic> envelope, {
    required bool allowTransportRetry,
  }) async {
    final normalized = normalizeHgBaseUrl(source);
    final method = asText(envelope['method'], fallback: 'GET').toUpperCase();
    final path = _authenticatedPath(asText(envelope['path']));
    var cookieHeader = _cookieStore.headerFor(normalized);
    if (cookieHeader.isEmpty &&
        normalized == _lastVerifiedAuthenticatedSource &&
        (token?.trim().isNotEmpty ?? false)) {
      cookieHeader = '_USER_TOKEN_=${token!.trim()}';
    }
    if (path.isEmpty) {
      throw const HgApiException('接口路径为空');
    }
    final encodedBody = asText(envelope['body']);
    Object? body;
    if (encodedBody.isNotEmpty) {
      try {
        body = jsonDecode(utf8.decode(base64Decode(encodedBody)));
      } on FormatException {
        throw const HgApiException('请求内容格式异常');
      }
    }

    // The upstream edge envelope has been retired. Its real API routes still
    // support direct requests and return CORS headers on the web, so native
    // and Pages use the same source instead of depending on a temporary tunnel.
    final attempts = allowTransportRetry ? 2 : 1;
    Object? lastError;
    for (var attempt = 0; attempt < attempts; attempt++) {
      try {
        final response = await _dio.request<dynamic>(
          '$normalized$path',
          data: body,
          options: Options(
            method: method,
            validateStatus: (_) => true,
            headers: {
              'Accept': 'application/json',
              if (!kIsWeb) 'Referer': '$normalized/',
              if (!kIsWeb) 'User-Agent': kHgUserAgent,
              if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
              if (body != null) 'Content-Type': 'application/json',
            },
          ),
        );
        _captureCookies(normalized, response);
        return _decodeResponse(response);
      } on DioException catch (error) {
        lastError = error;
        if (!_isRetryable(error) || attempt + 1 >= attempts) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
      }
    }
    if (lastError is DioException) throw lastError;
    throw const HgApiException('请求失败，请检查网络');
  }

  void _captureCookies(String source, Response<dynamic> response) {
    final values = response.headers['set-cookie'];
    if (values == null || values.isEmpty) return;
    if (_cookieStore.capture(source, values)) {
      unawaited(_cookieStore.persist());
    }
  }

  List<String> _candidateSources({
    required bool authenticated,
    required bool allowFallback,
  }) {
    final ranked = (_sourceRouter?.rankedSources ?? [baseUrl])
        .where((source) => source.isNotEmpty)
        .toList();
    final preferred = authenticated ? _lastVerifiedAuthenticatedSource : null;
    if (preferred != null) {
      ranked.remove(preferred);
      ranked.insert(0, preferred);
    }
    return ranked.take(allowFallback ? 4 : 1).toList(growable: false);
  }

  dynamic _decodeResponse(Response<dynamic> response) {
    final status = response.statusCode ?? 0;
    if (status == 401) {
      throw const HgLoginRequiredException('登录状态已失效，请重新登录');
    }
    if (status == 403) {
      throw const HgApiException('当前账号没有权限执行此操作', statusCode: 403);
    }
    if (status < 200 || status >= 300) {
      throw HgApiException('请求失败（HTTP $status）', statusCode: status);
    }

    dynamic jsonValue = response.data;
    if (jsonValue is String) {
      if (jsonValue.trim().isEmpty) return null;
      try {
        jsonValue = jsonDecode(jsonValue);
      } on FormatException {
        throw const HgApiException('接口返回格式异常');
      }
    }
    if (jsonValue is! Map) {
      throw const HgApiException('接口返回格式异常');
    }

    final envelope = Map<String, dynamic>.from(jsonValue);
    if (asInt(envelope['status']) == 1) {
      return envelope['data'];
    }
    final message = asText(envelope['msg'], fallback: '接口返回失败');
    throw HgApiException(message, statusCode: status);
  }

  bool _isLoginOrRegistrationPath(String path) {
    return path.startsWith('/api/account/login') ||
        path.startsWith('/api/account/register');
  }

  /// The upstream direct API authenticates account requests with a `token`
  /// query parameter. Playback and public content endpoints reject this
  /// parameter ("播放参数无效"), so only account and user-state routes use it.
  /// Changing this list requires updating test/hg_api_auth_test.dart.
  String _authenticatedPath(String path) {
    final activeToken = token?.trim() ?? '';
    if (path.isEmpty ||
        activeToken.isEmpty ||
        _isLoginOrRegistrationPath(path) ||
        !_requiresQueryToken(path) ||
        RegExp(r'(?:[?&])token=').hasMatch(path)) {
      return path;
    }
    final separator = path.contains('?') ? '&' : '?';
    return '$path${separator}token=${Uri.encodeQueryComponent(activeToken)}';
  }

  bool _requiresQueryToken(String path) {
    return path.startsWith('/api/account/') ||
        path.startsWith('/api/users/me/') ||
        RegExp(r'^/api/videos/\d+/(like|collect)(?:\?|$)').hasMatch(path) ||
        RegExp(r'^/api/posts/\d+/(like|collect)(?:\?|$)').hasMatch(path) ||
        RegExp(r'^/api/posts/\d+/comments/\d+/like(?:\?|$)').hasMatch(path) ||
        RegExp(r'^/api/videos/\d+/comments/\d+/like(?:\?|$)').hasMatch(path) ||
        RegExp(r'^/api/users/\d+/follow(?:\?|$)').hasMatch(path);
  }

  Future<bool> _confirmSessionInvalid(String expectedToken) {
    final active = _sessionVerification;
    if (active != null) return active;
    late final Future<bool> verification;
    verification = _verifySessionInvalid(expectedToken).whenComplete(() {
      if (identical(_sessionVerification, verification)) {
        _sessionVerification = null;
      }
    });
    _sessionVerification = verification;
    return verification;
  }

  Future<bool> _verifySessionInvalid(String expectedToken) async {
    final sources = <String>[];
    void addSource(String? source) {
      if (source == null || source.isEmpty || sources.contains(source)) return;
      sources.add(source);
    }

    addSource(_lastVerifiedAuthenticatedSource);
    for (final source in _sourceRouter?.rankedSources ?? [baseUrl]) {
      addSource(source);
    }
    final candidates = sources.take(4).toList(growable: false);
    if (candidates.isEmpty || token != expectedToken) return false;

    const envelope = <String, dynamic>{
      'method': 'GET',
      'path': '/api/account/me',
      'body': '',
      'content_type': '',
    };
    var rejected = 0;
    String? rejectedSource;
    for (final source in candidates) {
      if (token != expectedToken) return false;
      final stopwatch = Stopwatch()..start();
      try {
        await _requestOnSource(source, envelope, allowTransportRetry: false);
        if (token != expectedToken) return false;
        _lastVerifiedAuthenticatedSource = source;
        await _sourceRouter?.recordSuccess(
          source,
          stopwatch.elapsed,
          promote: true,
        );
        return false;
      } on HgLoginRequiredException {
        rejected++;
        rejectedSource ??= source;
      } on DioException {
        // An unreachable source cannot prove that the token is invalid.
      } on HgApiException {
        // Server-side or proxy errors also remain inconclusive.
      }
    }

    if (token != expectedToken || rejected == 0) return false;
    if (rejected >= 2) return true;

    // One rejecting source plus unreachable peers is ambiguous. A second
    // consecutive rejection from the same source avoids logging users out on
    // a single transient CDN edge response.
    final retrySource = rejectedSource;
    if (retrySource == null) return false;
    await Future<void>.delayed(const Duration(milliseconds: 180));
    if (token != expectedToken) return false;
    try {
      await _requestOnSource(retrySource, envelope, allowTransportRetry: false);
      _lastVerifiedAuthenticatedSource = retrySource;
      return false;
    } on HgLoginRequiredException {
      return token == expectedToken;
    } catch (_) {
      return false;
    }
  }

  ({String token, HgUser user}) _sessionFromData(
    Map<String, dynamic> data,
    String source,
  ) {
    final userRaw = data['user'];
    var sessionToken = asText(data['token']).trim();
    if (sessionToken.isEmpty) {
      sessionToken = asText(data['access_token']).trim();
    }
    if (sessionToken.isEmpty && userRaw is Map) {
      sessionToken = asText(userRaw['token']).trim();
    }
    if (sessionToken.isEmpty) {
      sessionToken = _cookieStore.authTokenFor(source) ?? '';
    }
    if (sessionToken.isEmpty) {
      if (kIsWeb) {
        throw const HgApiException('网页预览暂不支持账号登录，请使用客户端安装包');
      }
      throw const _HgLoginCredentialsMissing();
    }
    // Persist the upstream HttpOnly session value as a source-scoped cookie.
    // The query-token compatibility path remains available for older edges.
    _cookieStore.setAuthToken(source, sessionToken);
    unawaited(_cookieStore.persist());
    final user = userRaw is Map
        ? HgUser.fromJson(Map<String, dynamic>.from(userRaw))
        : HgUser.fromJson(data);
    return (token: sessionToken, user: user);
  }

  bool _isRetryable(DioException error) {
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.connectionError => true,
      DioExceptionType.badResponse => (error.response?.statusCode ?? 0) >= 500,
      _ => false,
    };
  }

  String _networkMessage(DioException error) {
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => '连接超时，请稍后重试',
      DioExceptionType.connectionError => '无法连接黄果短剧服务',
      DioExceptionType.badCertificate => '站点证书校验失败',
      _ => error.message ?? '网络请求失败',
    };
  }
}
