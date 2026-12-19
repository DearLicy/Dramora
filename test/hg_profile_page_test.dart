import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guomu/hg/api/hg_api.dart';
import 'package:guomu/hg/app_metadata.dart';
import 'package:guomu/hg/auth/app_controllers.dart';
import 'package:guomu/hg/models/hg_models.dart';
import 'package:guomu/hg/pages/detail_page.dart';
import 'package:guomu/hg/pages/edit_profile_sheet.dart';
import 'package:guomu/hg/pages/home_page.dart';
import 'package:guomu/hg/pages/profile_page.dart';
import 'package:guomu/hg/pages/root_shell.dart';
import 'package:guomu/hg/services/hg_announcement_service.dart';
import 'package:guomu/hg/theme/hg_theme.dart';
import 'package:guomu/hg/utils/hg_download_manager.dart';
import 'package:guomu/hg/utils/hg_format.dart';
import 'package:guomu/hg/utils/hg_local_history.dart';
import 'package:guomu/hg/widgets/hg_components.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ProfileApi extends HgApi {
  _ProfileApi({this.items = const []}) : super(baseUrl: 'https://example.test');

  final List<HgPlaylistItem> items;

  @override
  Future<HgPage<HgPlaylistItem>> myCollects({
    int page = 1,
    int size = 20,
  }) async {
    return HgPage<HgPlaylistItem>(
      items: items,
      pagination: HgPagination(
        page: 1,
        pages: 1,
        size: size,
        total: items.length,
      ),
    );
  }

  @override
  Future<int> unreadMessageCount() async => 0;
}

class _EditProfileApi extends _ProfileApi {
  final saves = <({String nickname, String sign, String color})>[];
  Completer<void>? nextSave;

  @override
  Future<HgUser> updateProfile({
    required String nickname,
    required String sign,
    required String avatarColor,
  }) async {
    saves.add((nickname: nickname, sign: sign, color: avatarColor));
    final pending = nextSave;
    nextSave = null;
    if (pending != null) await pending.future;
    return HgUser(
      id: 42,
      username: 'synthetic',
      nickname: nickname,
      sign: sign,
      avatarColor: avatarColor,
    );
  }
}

class _DelayedProfileApi extends _ProfileApi {
  final pending = Completer<HgPage<HgPlaylistItem>>();

  @override
  Future<HgPage<HgPlaylistItem>> myCollects({int page = 1, int size = 20}) =>
      pending.future;
}

Future<void> _pumpProfile(
  WidgetTester tester, {
  required _ProfileApi api,
  required SharedPreferences prefs,
  Brightness brightness = Brightness.light,
}) async {
  HgLocalHistory.resetQueueForTesting();
  final auth = AuthController(api, prefs);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<HgApi>.value(value: api),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: MaterialApp(
        theme: buildHgTheme(brightness),
        home: const ProfilePage(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

class _HistoryShellApi extends _ProfileApi {
  @override
  Future<HgHomeData> home() async => const HgHomeData();

  @override
  Future<HgPage<HgVideoCard>> feed({
    int page = 1,
    int size = 20,
    String sort = '',
  }) async => HgPage.fromJson({'items': []}, HgVideoCard.fromJson);

  @override
  Future<HgPage<HgVideoCard>> homeRecommendationsPage({
    int page = 1,
    int size = 20,
  }) async => HgPage.fromJson({'items': []}, HgVideoCard.fromJson);

  @override
  Future<List<HgRankItem>> rank(String kind) async => [];

  @override
  Future<HgPage<HgTopic>> topics({int page = 1, int size = 12}) async =>
      HgPage.fromJson({'items': []}, HgTopic.fromJson);

  @override
  Future<List<HgVideoCategory>> videoCategories() async => [];
}

class _HistoryShellDownloads extends HgDownloadManager {
  _HistoryShellDownloads(super.api, super.prefs);

  @override
  Future<void> checkForUpdates() async {}
}

Future<void> _mountHistoryShell(
  WidgetTester tester, {
  _HistoryShellApi? apiOverride,
  Set<int> favorites = const {},
}) async {
  const emptyFeed =
      '{"schema_version":1,"updated_at":"2020-01-01T00:00:00Z","announcements":[]}';
  final now = DateTime.now().toIso8601String();
  final user = HgUser(
    id: 42,
    username: 'synthetic',
    nickname: '合成测试账户',
    favoriteVideoIds: favorites,
  );
  SharedPreferences.setMockInitialValues({
    'guomu.hg.token': 'synthetic-profile-history',
    'guomu.hg.user': jsonEncode(user.toJson()),
    'guomu.release.seen': HgAppMetadata.versionLabel,
    'guomu.update.last_checked.v1': now,
    'guomu.review.prompt.shown.v1': true,
    HgAnnouncementController.cacheKey: emptyFeed,
    HgAnnouncementController.lastCheckedKey: now,
  });
  HgLocalHistory.resetQueueForTesting();
  final prefs = await SharedPreferences.getInstance();
  final api = apiOverride ?? _HistoryShellApi();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<HgApi>.value(value: api),
        ChangeNotifierProvider(create: (_) => AuthController(api, prefs)),
        ChangeNotifierProvider(create: (_) => SourceController(prefs)),
        ChangeNotifierProvider<HgDownloadManager>(
          create: (_) => _HistoryShellDownloads(api, prefs),
        ),
        ChangeNotifierProvider(
          create: (_) =>
              HgAnnouncementController(prefs, fetcher: (_) async => emptyFeed),
        ),
      ],
      child: MaterialApp(
        theme: buildHgTheme(Brightness.light),
        home: const RootShell(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();
}

const _collectionCard = HgVideoCard(id: 78, title: '合成收藏短剧', cover: '');

HgPage<HgPlaylistItem> _collectionPage(bool included) => HgPage<HgPlaylistItem>(
  items: [
    if (included)
      const HgPlaylistItem(id: 78, videoId: 78, title: '合成收藏短剧', cover: ''),
  ],
  pagination: HgPagination(
    page: 1,
    pages: 1,
    size: 30,
    total: included ? 1 : 0,
  ),
);

class _FavoriteShellApi extends _HistoryShellApi {
  _FavoriteShellApi({required this.collected});

  bool collected;
  int reads = 0;
  final videoReads = <int>[];
  final writes = <(int, bool)>[];
  Completer<void>? nextWrite;
  Completer<HgPage<HgPlaylistItem>>? nextRead;
  Completer<HgVideoDetail>? nextVideoRead;

  @override
  Future<HgHomeData> home() async =>
      const HgHomeData(featured: [_collectionCard]);

  @override
  Future<HgVideoDetail> video(int id) async {
    videoReads.add(id);
    final pending = nextVideoRead;
    nextVideoRead = null;
    if (pending != null) return pending.future;
    return HgVideoDetail.fromJson({
      'id': _collectionCard.id,
      'title': _collectionCard.title,
      'cover': '',
      'episode_count': 1,
      'episodes': [
        {'ep_num': 1},
      ],
    });
  }

  @override
  Future<void> collect(int videoId, bool on) async {
    writes.add((videoId, on));
    final pending = nextWrite;
    nextWrite = null;
    await pending?.future;
    collected = on;
  }

  @override
  Future<HgPage<HgPlaylistItem>> myCollects({
    int page = 1,
    int size = 20,
  }) async {
    reads++;
    final pending = nextRead;
    nextRead = null;
    return pending?.future ?? _collectionPage(collected);
  }
}

final _collectionsProfile = find.byKey(const ValueKey('hg-nav-item-4'));
final _collectionsHome = find.byKey(const ValueKey('hg-nav-item-0'));
final _favoriteInProfile = find.byKey(
  const ValueKey('hg-profile-library-card-78'),
);

Future<void> _openFavoriteFromHome(WidgetTester tester) async {
  final homeCard = find.byWidgetPredicate(
    (w) => w is HgVideoRailCard && w.video.id == _collectionCard.id,
  );
  await tester.ensureVisible(homeCard);
  await tester.tap(homeCard);
  await tester.pumpAndSettle();
  expect(find.byType(DramaDetailPage), findsOneWidget);
  await tester.tap(find.byKey(const ValueKey('hg-detail-follow')));
  await tester.pump();
}

Future<void> _backFromFavoriteDetail(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(DramaDetailPage),
      matching: find.byIcon(Icons.arrow_back_ios_new_rounded),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byType(DramaDetailPage), findsNothing);
}

void _favoriteViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 930);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _saveSampleProgress(int episode, int percent) =>
    HgLocalHistory.save(
      videoId: 51,
      title: '历史进度回归短剧',
      cover: '',
      episode: episode,
      totalEpisodes: 6,
      positionMs: percent * 1000,
      durationMs: 100000,
    );

void main() {
  testWidgets(
    'profile locks the submitted draft, then keeps it on 503 for retry',
    (tester) async {
      tester.view.physicalSize = const Size(390, 930);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const user = HgUser(
        id: 42,
        username: 'synthetic',
        nickname: '已确认昵称',
        sign: '已确认签名',
      );
      SharedPreferences.setMockInitialValues({
        'guomu.hg.token': 'synthetic-profile-retry',
        'guomu.hg.user': jsonEncode(user.toJson()),
      });
      final prefs = await SharedPreferences.getInstance();
      final api = _EditProfileApi();
      await _pumpProfile(tester, api: api, prefs: prefs);
      await tester.tap(find.byKey(const ValueKey('hg-profile-avatar')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑资料'));
      await tester.pumpAndSettle();

      final nickname = find.byType(EditableText).first;
      final sign = find.byType(EditableText).last;
      final save = find.text('保存资料');
      final color = kHgAvatarPalette.first;
      Finder swatch(String hex) => find.byWidgetPredicate((widget) {
        if (widget is! AnimatedContainer) return false;
        final decoration = widget.decoration;
        return decoration is BoxDecoration &&
            decoration.shape == BoxShape.circle &&
            decoration.color == colorFromHex(hex);
      });
      final selectedSwatch = find.descendant(
        of: swatch(color),
        matching: find.byIcon(Icons.check_rounded),
      );

      await tester.ensureVisible(swatch(color));
      await tester.tap(swatch(color));
      await tester.ensureVisible(nickname);
      await tester.enterText(nickname, '待保存昵称');
      await tester.ensureVisible(sign);
      await tester.enterText(sign, '待保存签名');
      final pending = Completer<void>();
      api.nextSave = pending;
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pump();

      const draftNickname = '待保存昵称';
      const draftSign = '待保存签名';
      final submitted = (
        nickname: draftNickname,
        sign: draftSign,
        color: color,
      );
      expect(api.saves, [submitted]);

      final otherColor = swatch(kHgAvatarPalette.last);
      await tester.ensureVisible(otherColor);
      await tester.tap(otherColor);
      await tester.pump();
      final stillSelectedDuringSave = selectedSwatch.evaluate().isNotEmpty;
      final nicknameLocked = tester.widget<EditableText>(nickname).readOnly;
      final signLocked = tester.widget<EditableText>(sign).readOnly;

      pending.completeError(const HgApiException('资料保存暂时不可用', statusCode: 503));
      await tester.pumpAndSettle();

      expect(stillSelectedDuringSave, isTrue, reason: '保存途中不能切换待提交的头像色');
      expect(nicknameLocked, isTrue, reason: '提交过程中不得丢弃后来输入的昵称');
      expect(signLocked, isTrue, reason: '提交过程中不得丢弃后来输入的签名');
      expect(find.text('资料保存暂时不可用'), findsOneWidget);
      expect(tester.widget<EditableText>(nickname).readOnly, isFalse);
      expect(tester.widget<EditableText>(sign).readOnly, isFalse);
      expect(
        tester.widget<EditableText>(nickname).controller.text,
        draftNickname,
      );
      expect(tester.widget<EditableText>(sign).controller.text, draftSign);
      expect(selectedSwatch, findsOneWidget);
      expect(prefs.getString('guomu.hg.user'), jsonEncode(user.toJson()));

      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(api.saves, [submitted, submitted]);
      expect(save, findsNothing);
      expect(find.text(draftNickname), findsWidgets);
      final storedUser = HgUser.fromJson(
        jsonDecode(prefs.getString('guomu.hg.user')!) as Map<String, dynamic>,
      );
      expect(storedUser.nickname, draftNickname);
      expect(storedUser.sign, draftSign);
      expect(storedUser.avatarColor, color);
      await tester.tap(find.text('编辑资料'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<EditableText>(nickname).controller.text,
        draftNickname,
      );
      expect(tester.widget<EditableText>(sign).controller.text, draftSign);
      expect(selectedSwatch, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final selectSwatch in [false, true]) {
    testWidgets(
      'profile save ${selectSwatch ? 'uses chosen' : 'preserves default'} avatar color',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const user = HgUser(
          id: 42,
          username: 'synthetic',
          nickname: '合成昵称',
          sign: '合成签名',
        );
        SharedPreferences.setMockInitialValues({
          'guomu.hg.token': 'synthetic-profile',
          'guomu.hg.user': jsonEncode(user.toJson()),
        });
        final prefs = await SharedPreferences.getInstance();
        final api = _EditProfileApi();
        await _pumpProfile(tester, api: api, prefs: prefs);
        await tester.tap(find.byKey(const ValueKey('hg-profile-avatar')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('编辑资料'));
        await tester.pumpAndSettle();
        if (selectSwatch) {
          final swatch = find.byWidgetPredicate((widget) {
            if (widget is! AnimatedContainer) return false;
            final decoration = widget.decoration;
            return decoration is BoxDecoration &&
                decoration.shape == BoxShape.circle &&
                decoration.color == colorFromHex(kHgAvatarPalette.last);
          });
          await tester.ensureVisible(swatch);
          await tester.tap(swatch);
          await tester.pumpAndSettle();
        }
        final nickname = find.byType(TextFormField).first;
        await tester.ensureVisible(nickname);
        await tester.enterText(nickname, '修改后的昵称');
        final save = find.text('保存资料');
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pumpAndSettle();

        final color = selectSwatch ? kHgAvatarPalette.last : user.avatarColor;
        expect(api.saves, [
          (nickname: '修改后的昵称', sign: user.sign, color: color),
        ]);
        expect(
          prefs.getString('guomu.hg.user'),
          contains('"avatar_color":"$color"'),
        );
        expect(find.text('保存资料'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final fails in [false, true]) {
    testWidgets(
      'history ignores a late collections ${fails ? 'error' : 'result'}',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final user = HgUser(id: 1, username: 'guest-test', nickname: 'Test');
        SharedPreferences.setMockInitialValues({
          'guomu.hg.token': 'test-token',
          'guomu.hg.user': jsonEncode(user.toJson()),
        });
        final prefs = await SharedPreferences.getInstance();
        final api = _DelayedProfileApi();
        await _pumpProfile(tester, api: api, prefs: prefs);
        await tester.tap(find.text('历史'));
        await tester.pumpAndSettle();
        expect(find.text('还没有观看记录'), findsOneWidget);
        if (fails) {
          api.pending.completeError(StateError('late test error'));
        } else {
          api.pending.complete(
            const HgPage<HgPlaylistItem>(
              items: [
                HgPlaylistItem(
                  id: 42,
                  videoId: 42,
                  title: '只在追剧列表中',
                  cover: '',
                ),
              ],
              pagination: HgPagination(page: 1, pages: 1, size: 30, total: 1),
            ),
          );
        }
        await tester.pumpAndSettle();
        expect(find.text('还没有观看记录'), findsOneWidget);
        expect(find.text('只在追剧列表中'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final saved in [false, true]) {
    testWidgets(
      'profile collection reflects ${saved ? 'removing' : 'adding'} a favorite from home',
      (tester) async {
        _favoriteViewport(tester);
        final api = _FavoriteShellApi(collected: saved);
        await _mountHistoryShell(
          tester,
          apiOverride: api,
          favorites: {if (saved) _collectionCard.id},
        );
        await tester.tap(_collectionsProfile);
        await tester.pumpAndSettle();
        expect(_favoriteInProfile, saved ? findsOneWidget : findsNothing);
        final before = api.reads;

        await tester.tap(_collectionsHome);
        await tester.pumpAndSettle();
        await _openFavoriteFromHome(tester);
        await tester.pumpAndSettle();
        expect(api.writes, [(_collectionCard.id, !saved)]);
        expect(api.collected, !saved);
        await _backFromFavoriteDetail(tester);
        expect(api.reads, before);

        await tester.tap(_collectionsProfile);
        await tester.pumpAndSettle();
        expect(_favoriteInProfile, saved ? findsNothing : findsOneWidget);
        expect(api.reads, before + 1);

        await tester.tap(_collectionsHome);
        await tester.pumpAndSettle();
        await tester.tap(_collectionsProfile);
        await tester.pumpAndSettle();
        expect(api.reads, before + 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'a favorite detail can be retried from the dock after initial 503',
    (tester) async {
      tester.view.physicalSize = const Size(390, 620);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = _FavoriteShellApi(collected: true);
      await _mountHistoryShell(tester, apiOverride: api, favorites: {78});
      await tester.tap(_collectionsProfile);
      await tester.pumpAndSettle();
      await tester.ensureVisible(_favoriteInProfile);
      final firstLoad = Completer<HgVideoDetail>();
      api.nextVideoRead = firstLoad;
      await tester.tap(_favoriteInProfile);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final detail = find.byType(DramaDetailPage);
      final dock = find.byKey(const ValueKey('hg-detail-action-dock'));
      Finder dockButton(String label) => find.descendant(
        of: dock,
        matching: find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((widget) => widget is FilledButton),
        ),
      );
      final loading = dockButton('加载中…');
      expect(detail, findsOneWidget);
      expect(api.videoReads, [78]);
      expect(tester.widget<FilledButton>(loading).onPressed, isNull);

      firstLoad.completeError(const HgApiException('详情暂时不可用', statusCode: 503));
      await tester.pumpAndSettle();
      final retry = dockButton('重试加载').hitTestable();
      expect(retry, findsOneWidget, reason: '首屏的固定操作栏必须在请求已失败时提供可点击的重试');
      expect(loading, findsNothing);
      expect(api.videoReads, [78]);
      await tester.tap(retry);
      await tester.pumpAndSettle();

      expect(api.videoReads, [78, 78]);
      expect(detail, findsOneWidget);
      expect(dockButton('立即播放 · 第 1 集').hitTestable(), findsOneWidget);
      expect(
        tester.widget<FilledButton>(dockButton('立即播放 · 第 1 集')).onPressed,
        isNotNull,
      );

      await _backFromFavoriteDetail(tester);
      expect(_favoriteInProfile, findsOneWidget);
      expect(api.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('resizing the root keeps the selected library and progress', (
    tester,
  ) async {
    _favoriteViewport(tester);
    final api = _FavoriteShellApi(collected: false);
    await _mountHistoryShell(tester, apiOverride: api);
    await _saveSampleProgress(2, 37);
    await tester.tap(_collectionsProfile);
    await tester.pumpAndSettle();
    await tester.tap(find.text('历史'));
    await tester.pumpAndSettle();

    final progress = find.text('看到 2/6 集');
    final bar = find.byType(HgAppBottomBar);
    expect(progress, findsOneWidget);
    expect(find.text('37%'), findsOneWidget);
    final previousReads = api.reads;

    for (final (windowWidth, shellWidth) in [(900.0, 560.0), (390.0, 390.0)]) {
      tester.view.physicalSize = Size(windowWidth, 930);
      await tester.pumpAndSettle();

      expect(bar, findsOneWidget);
      expect(tester.getSize(bar).width, shellWidth);
      expect(progress, findsOneWidget);
      expect(find.text('37%'), findsOneWidget);
      expect(api.reads, previousReads);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Tab stays in the visible root page and its navigation', (
    tester,
  ) async {
    _favoriteViewport(tester);
    await _mountHistoryShell(tester);
    final search = find.text('搜索短剧、演员或题材', skipOffstage: false);
    final searchFocus = Focus.of(tester.element(search));
    expect(searchFocus.canRequestFocus, isTrue);
    searchFocus.requestFocus();
    await tester.pumpAndSettle();
    expect(searchFocus.hasPrimaryFocus, isTrue);

    await tester.tap(find.byKey(const ValueKey('hg-nav-item-1')));
    await tester.pumpAndSettle();
    expect(searchFocus.canRequestFocus, isFalse);
    expect(searchFocus.hasFocus, isFalse);
    final theaterFilter = find.text('全部').hitTestable();
    expect(theaterFilter, findsOneWidget);
    final theaterFocus = Focus.of(tester.element(theaterFilter));
    expect(theaterFocus.canRequestFocus, isTrue);
    var reachedTheater = false;
    for (var i = 0; i < 20; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final focused = FocusManager.instance.primaryFocus?.context;
      expect(focused?.findAncestorWidgetOfExactType<HomePage>(), isNull);
      if (theaterFocus.hasPrimaryFocus) {
        reachedTheater = true;
      }
    }
    expect(reachedTheater, isTrue);

    await tester.tap(_collectionsHome);
    await tester.pumpAndSettle();
    expect(theaterFocus.canRequestFocus, isFalse);
    expect(Focus.of(tester.element(search)), same(searchFocus));
    expect(searchFocus.canRequestFocus, isTrue);
    for (var i = 0; i < 20 && !searchFocus.hasPrimaryFocus; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    expect(searchFocus.hasPrimaryFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late collection writes and reads respect the visible choice', (
    tester,
  ) async {
    _favoriteViewport(tester);
    final api = _FavoriteShellApi(collected: false);
    await _mountHistoryShell(tester, apiOverride: api);
    await tester.tap(_collectionsProfile);
    await tester.pumpAndSettle();
    final before = api.reads;
    final write = Completer<void>();
    api.nextWrite = write;
    await tester.tap(_collectionsHome);
    await tester.pumpAndSettle();
    await _openFavoriteFromHome(tester);
    await _backFromFavoriteDetail(tester);
    await tester.tap(_collectionsProfile);
    await tester.pumpAndSettle();
    expect(api.reads, before);
    expect(_favoriteInProfile, findsNothing);

    final older = Completer<HgPage<HgPlaylistItem>>();
    api.nextRead = older;
    write.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.reads, before + 1);
    expect(api.collected, isTrue);

    await tester.tap(_collectionsHome);
    await tester.pumpAndSettle();
    await _openFavoriteFromHome(tester);
    await _backFromFavoriteDetail(tester);
    expect(api.collected, isFalse);
    final newer = Completer<HgPage<HgPlaylistItem>>();
    api.nextRead = newer;
    await tester.tap(_collectionsProfile);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.reads, before + 2);

    newer.complete(_collectionPage(false));
    await tester.pumpAndSettle();
    expect(_favoriteInProfile, findsNothing);
    older.complete(_collectionPage(true));
    await tester.pumpAndSettle();
    expect(_favoriteInProfile, findsNothing);
    expect(find.text('还没有追剧'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed collection refresh keeps cards and can be retried', (
    tester,
  ) async {
    _favoriteViewport(tester);
    final api = _FavoriteShellApi(collected: true);
    await _mountHistoryShell(tester, apiOverride: api, favorites: {78});
    await tester.tap(_collectionsProfile);
    await tester.pumpAndSettle();
    expect(_favoriteInProfile, findsOneWidget);
    final before = api.reads;

    final failed = Completer<HgPage<HgPlaylistItem>>();
    api.nextRead = failed;
    await tester.drag(
      find.byKey(const PageStorageKey<String>('profile-true')),
      const Offset(0, 360),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.reads, before + 1);
    expect(_favoriteInProfile, findsOneWidget);
    failed.completeError(const HgApiException('合成刷新失败', statusCode: 503));
    await tester.pumpAndSettle();

    final retry = find.text('刷新失败，重试');
    expect(_favoriteInProfile, findsOneWidget);
    expect(retry.hitTestable(), findsOneWidget);

    await tester.tap(find.text('历史'));
    await tester.pumpAndSettle();
    expect(find.text('还没有观看记录'), findsOneWidget);
    expect(retry, findsNothing);
    await tester.tap(find.text('追剧'));
    await tester.pumpAndSettle();
    expect(retry.hitTestable(), findsOneWidget);
    expect(_favoriteInProfile, findsOneWidget);
    expect(api.reads, before + 1);

    api.collected = false;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(api.reads, before + 2);
    expect(retry, findsNothing);
    expect(_favoriteInProfile, findsNothing);
    expect(find.text('还没有追剧'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final saved in [false, true]) {
    testWidgets(
      'detail ${saved ? 'unfollow' : 'follow'} waits, rolls back and can retry',
      (tester) async {
        _favoriteViewport(tester);
        final pending = Completer<void>();
        final api = _FavoriteShellApi(collected: saved)..nextWrite = pending;
        await _mountHistoryShell(
          tester,
          apiOverride: api,
          favorites: {if (saved) _collectionCard.id},
        );
        await _openFavoriteFromHome(tester);

        final button = find.byKey(const ValueKey('hg-detail-follow'));
        Finder label(String text) => find.descendant(
          of: button,
          matching: find.text(text),
        );
        final expected = (_collectionCard.id, !saved);
        expect(api.writes, [expected]);
        expect(label('处理中'), findsOneWidget);
        expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
        await tester.tapAt(tester.getCenter(button));
        await tester.pump();
        expect(api.writes, [expected]);
        expect(api.collected, saved);

        pending.completeError(const HgApiException('合成收藏暂不可用'));
        await tester.pumpAndSettle();
        expect(find.text('合成收藏暂不可用'), findsOneWidget);
        expect(label(saved ? '已追剧' : '追剧'), findsOneWidget);
        expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);

        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(api.writes, [expected, expected]);
        expect(api.collected, !saved);
        expect(label(saved ? '追剧' : '已追剧'), findsOneWidget);
        expect(label('处理中'), findsNothing);
        expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a failed favorite does not invalidate the profile cache', (
    tester,
  ) async {
    _favoriteViewport(tester);
    final api = _FavoriteShellApi(collected: false);
    await _mountHistoryShell(tester, apiOverride: api);
    await tester.tap(_collectionsProfile);
    await tester.pumpAndSettle();
    final before = api.reads;
    final write = Completer<void>();
    api.nextWrite = write;
    await tester.tap(_collectionsHome);
    await tester.pumpAndSettle();
    await _openFavoriteFromHome(tester);
    write.completeError(const HgApiException('合成收藏失败'));
    await tester.pumpAndSettle();
    expect(find.text('合成收藏失败'), findsOneWidget);
    await _backFromFavoriteDetail(tester);
    await tester.tap(_collectionsProfile);
    await tester.pumpAndSettle();
    expect(api.reads, before);
    expect(_favoriteInProfile, findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final leaveHistory in [false, true]) {
    testWidgets(
      'watch history refreshes after playback elsewhere ${leaveHistory ? 'when selected again' : 'on returning to profile'}',
      (tester) async {
        tester.view.physicalSize = const Size(390, 930);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await _mountHistoryShell(tester);
        await _saveSampleProgress(1, 20);

        final profile = find.byKey(const ValueKey('hg-nav-item-4'));
        final home = find.byKey(const ValueKey('hg-nav-item-0'));
        final history = find.text('历史');
        await tester.tap(profile);
        await tester.pumpAndSettle();
        await tester.tap(history);
        await tester.pumpAndSettle();
        expect(find.text('看到 1/6 集'), findsOneWidget);
        expect(find.text('20%'), findsOneWidget);

        if (leaveHistory) {
          await tester.ensureVisible(find.text('追剧'));
          await tester.tap(find.text('追剧'));
          await tester.pumpAndSettle();
          expect(find.text('还没有追剧'), findsOneWidget);
        }
        await tester.tap(home);
        await tester.pumpAndSettle();
        // Represents a completed player progress write while Profile is hidden.
        await _saveSampleProgress(3, 70);
        expect((await HgLocalHistory.find(51))?.lastEpisode, 3);

        await tester.tap(profile);
        await tester.pumpAndSettle();
        if (leaveHistory) {
          await tester.ensureVisible(history);
          await tester.tap(history);
          await tester.pumpAndSettle();
        }
        expect(find.text('看到 3/6 集'), findsOneWidget);
        expect(find.text('70%'), findsOneWidget);
        expect(find.text('看到 1/6 集'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('guest profile keeps one login entry and shows sync benefits', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await _pumpProfile(tester, api: _ProfileApi(), prefs: prefs);

    expect(find.byKey(const ValueKey('hg-profile-login')), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
    expect(find.text('登录后可用'), findsOneWidget);
    expect(find.text('多设备续播'), findsOneWidget);
    expect(find.text('追剧与收藏同步'), findsOneWidget);
    expect(find.text('点赞与消息同步'), findsOneWidget);
    expect(find.byKey(const ValueKey('hg-profile-settings')), findsOneWidget);
    expect(find.byKey(const ValueKey('hg-profile-messages')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('library grid adapts to two columns on a narrow dark screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final user = HgUser(
      id: 338861,
      username: 'DearLicy',
      nickname: 'DearLicy',
      counts: const {'following': 2, 'follower': 3, 'like': 4},
    );
    SharedPreferences.setMockInitialValues({
      'guomu.hg.token': 'test-token',
      'guomu.hg.user': jsonEncode(user.toJson()),
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _ProfileApi(
      items: const [
        HgPlaylistItem(
          id: 1,
          videoId: 1,
          title: '回归短剧一',
          cover: '',
          lastEpisode: 2,
          totalEpisodes: 6,
          positionMs: 30000,
          durationMs: 100000,
        ),
        HgPlaylistItem(
          id: 2,
          videoId: 2,
          title: '回归短剧二',
          cover: '',
          lastEpisode: 1,
          totalEpisodes: 4,
        ),
        HgPlaylistItem(
          id: 3,
          videoId: 3,
          title: '回归短剧三',
          cover: '',
          lastEpisode: 3,
          totalEpisodes: 8,
        ),
      ],
    );

    await _pumpProfile(
      tester,
      api: api,
      prefs: prefs,
      brightness: Brightness.dark,
    );

    expect(find.byKey(const ValueKey('hg-profile-avatar')), findsOneWidget);
    expect(find.byKey(const ValueKey('hg-profile-messages')), findsOneWidget);
    expect(find.byKey(const ValueKey('hg-profile-settings')), findsOneWidget);
    expect(find.byIcon(Icons.edit_rounded), findsOneWidget);

    final gridFinder = find.byKey(const ValueKey('hg-profile-library-grid'));
    expect(gridFinder, findsOneWidget);
    final grid = tester.widget<SliverGrid>(gridFinder);
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithMaxCrossAxisExtent;
    expect(delegate.maxCrossAxisExtent, 140);

    final first = tester.getTopLeft(
      find.byKey(const ValueKey('hg-profile-library-card-1')),
    );
    final second = tester.getTopLeft(
      find.byKey(const ValueKey('hg-profile-library-card-2')),
    );
    final third = tester.getTopLeft(
      find.byKey(const ValueKey('hg-profile-library-card-3')),
    );
    expect(second.dy, closeTo(first.dy, 0.5));
    expect(third.dy, greaterThan(first.dy));
    expect(third.dx, closeTo(first.dx, 0.5));

    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    final expectedTrack = buildHgTheme(
      Brightness.dark,
    ).colorScheme.outlineVariant.withValues(alpha: 0.72);
    expect(progress.backgroundColor, expectedTrack);
    expect(tester.takeException(), isNull);
  });
}
