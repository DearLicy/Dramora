import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_flags.dart';
import '../app_metadata.dart';
import '../auth/app_controllers.dart';
import '../navigation/hg_route_observer.dart';
import '../theme/hg_theme.dart';
import '../utils/hg_download_manager.dart';
import '../services/hg_announcement_service.dart';
import '../services/hg_deep_link_service.dart';
import '../services/hg_notification_service.dart';
import '../services/hg_settings.dart';
import '../utils/hg_update_service.dart';
import 'category_page.dart';
import 'announcements_page.dart';
import 'announcement_sheet.dart';
import 'detail_page.dart';
import 'downloads_page.dart';
import 'home_page.dart';
import 'posts_page.dart';
import 'profile_page.dart';
import 'review_prompt.dart';
import 'rank_page.dart';
import 'settings_page.dart';
import 'login_sheet.dart';
import '../widgets/hg_adaptive_sheet.dart';
import 'update_sheet.dart';

class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell>
    with WidgetsBindingObserver, RouteAware {
  static const _releaseSeenKey = 'guomu.release.seen';
  static const _updateCheckedKey = 'guomu.update.last_checked.v1';

  static const _pages = [
    HomePage(),
    CategoryPage(),
    PostsPage(showBack: false),
    RankPage(),
    ProfilePage(),
  ];

  static const _items = [
    (Icons.home_outlined, Icons.home_rounded, '首页'),
    (Icons.grid_view_outlined, Icons.grid_view_rounded, '剧场'),
    (Icons.forum_outlined, Icons.forum_rounded, '吃瓜'),
    (Icons.emoji_events_outlined, Icons.emoji_events_rounded, '榜单'),
    (Icons.person_outline_rounded, Icons.person_rounded, '我的'),
  ];

  int _index = 0;
  final Set<int> _visited = {0};
  // The narrow and wide layouts wrap the same live navigation shell.
  final _appShellKey = GlobalKey<ScaffoldState>();
  bool _sourceSheetShown = false;
  AuthController? _auth;
  ModalRoute<dynamic>? _route;
  bool _sessionExpiredSheetScheduled = false;
  bool _announcementSheetOpen = false;
  final Set<String> _dismissedAnnouncementIds = {};
  bool _startupChecksRunning = false;
  String? _pendingAnnouncementId;
  final Set<(int, bool)> _openNotificationDramas = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      unawaited(
        maybeShowHgReviewPrompt(
          context,
          prefs,
          canPresent: () =>
              _index == 0 &&
              !_startupChecksRunning &&
              !_sessionExpiredSheetScheduled &&
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed &&
              ModalRoute.isCurrentOf(context) == true,
        ),
      );
      unawaited(
        HgDeepLinkService.initialize(
          onLink: (uri) async {
            final id = int.tryParse(
              uri.pathSegments.isEmpty ? '' : uri.pathSegments.last,
            );
            if (id == null || !mounted) return;
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => DramaDetailPage(videoId: id),
              ),
            );
          },
        ),
      );
      _startupChecksRunning = true;
      HgNotificationService.setTapHandler(_handleNotificationPayload);
      final downloads = context.read<HgDownloadManager>();
      downloads.onUpdateFound = (task, count) async {
        if (prefs.getBool(HgSettingsKeys.notificationsEnabled) ?? true) {
          await HgNotificationService.showDramaUpdate(task, count);
        }
      };
      downloads.onDownloadCompleted = (task) async {
        if (prefs.getBool(HgSettingsKeys.notificationsEnabled) ?? true) {
          await HgNotificationService.showOfflineReady(task);
        }
      };
      unawaited(_runStartupChecks());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_route != null) hgRouteObserver.unsubscribe(this);
    HgNotificationService.setTapHandler(null);
    _auth?.removeListener(_handleAuthChanged);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && !identical(route, _route)) {
      if (_route != null) hgRouteObserver.unsubscribe(this);
      _route = route;
      hgRouteObserver.subscribe(this, route);
    }
    final auth = context.read<AuthController>();
    if (identical(_auth, auth)) return;
    _auth?.removeListener(_handleAuthChanged);
    _auth = auth..addListener(_handleAuthChanged);
    _handleAuthChanged();
  }

  @override
  void didPopNext() {
    if (!mounted || _startupChecksRunning) return;
    final pending = _pendingAnnouncementId;
    if (pending != null) {
      _pendingAnnouncementId = null;
      unawaited(_maybeShowAnnouncement(requestedId: pending));
    } else {
      unawaited(_maybeShowAnnouncement());
    }
  }

  void _handleAuthChanged() {
    if (!mounted || !(_auth?.takeSessionExpiredNotice() ?? false)) return;
    if (_sessionExpiredSheetScheduled) return;
    _sessionExpiredSheetScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _sessionExpiredSheetScheduled = false;
      if (!mounted || (_auth?.isLoggedIn ?? false)) return;
      await showLoginSheet(context, message: '登录状态已失效，请重新登录');
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(context.read<HgDownloadManager>().checkForUpdates());
      unawaited(_refreshAnnouncementsOnResume());
    }
  }

  Future<void> _runStartupChecks() async {
    _startupChecksRunning = true;
    try {
      if (kIsWeb && kHgWebPreviewOnly) {
        await Future<void>.delayed(const Duration(milliseconds: 420));
        if (!mounted) return;
        await showHgAdaptiveSheet<void>(
          context,
          child: const _WebPreviewNotice(),
        );
      }
      await _maybeShowReleaseNotes();
      if (mounted) await _maybeCheckUpdate();
      if (mounted) unawaited(_refreshAnnouncements(force: true));
      if (mounted) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (mounted) await context.read<HgDownloadManager>().checkForUpdates();
      }
    } finally {
      _startupChecksRunning = false;
      if (mounted) {
        final pending = _pendingAnnouncementId;
        if (pending != null) {
          _pendingAnnouncementId = null;
          unawaited(_maybeShowAnnouncement(requestedId: pending));
        } else {
          unawaited(_maybeShowAnnouncement());
        }
      }
    }
  }

  Future<void> _refreshAnnouncementsOnResume() async {
    if (!mounted) return;
    await context.read<HgAnnouncementController>().refreshIfStale();
    if (mounted) await _maybeShowAnnouncement();
  }

  Future<void> _refreshAnnouncements({required bool force}) async {
    if (!mounted) return;
    final controller = context.read<HgAnnouncementController>();
    await controller.refresh(force: force);
    if (mounted) await _maybeShowAnnouncement();
  }

  Future<void> _maybeShowAnnouncement({String? requestedId}) async {
    if (!mounted) return;
    if (_announcementSheetOpen || _startupChecksRunning) {
      if (requestedId != null) _pendingAnnouncementId = requestedId;
      return;
    }
    final controller = context.read<HgAnnouncementController>();
    await controller.bootstrap();
    if (!mounted) return;
    if (_announcementSheetOpen || ModalRoute.of(context)?.isCurrent != true) {
      // Recompute automatic notices on return; only explicit taps need queuing.
      if (requestedId != null) _pendingAnnouncementId = requestedId;
      return;
    }
    final announcement = requestedId == null
        ? controller.nextEligibleIgnoring(_dismissedAnnouncementIds)
        : controller.announcementById(requestedId);
    if (announcement == null) return;

    _announcementSheetOpen = true;
    try {
      final handled =
          controller.isAcknowledged(announcement.id) ||
          controller.isSnoozed(announcement.id);
      final decision = await showHgAnnouncementSheet(
        context,
        announcement,
        handled: handled,
      );
      if (!mounted) return;
      if (decision == HgAnnouncementDecision.today) {
        await controller.snoozeToday(announcement.id);
      } else if (decision == HgAnnouncementDecision.acknowledge) {
        await controller.acknowledge(announcement.id);
      } else if (!handled) {
        // A back gesture or tap outside closes this popup, not the unread
        // announcement. Keep that dismissal only for this app session.
        _dismissedAnnouncementIds.add(announcement.id);
      }
    } finally {
      _announcementSheetOpen = false;
    }
  }

  Future<void> _handleNotificationPayload(String payload) async {
    final separator = payload.indexOf(':');
    if (!mounted || separator < 1) return;
    final kind = payload.substring(0, separator);
    final id = payload.substring(separator + 1).trim();
    if (id.isEmpty) return;
    if (kind == 'drama' || kind == 'download') {
      final videoId = int.tryParse(id, radix: 10);
      if (videoId != null && videoId > 0) {
        await _openNotificationDrama(videoId, fromDownload: kind == 'download');
      }
      return;
    }
    if (kind != 'announcement') return;
    final controller = context.read<HgAnnouncementController>();
    await controller.bootstrap();
    var announcement = controller.announcementById(id);
    if (announcement == null) {
      await controller.refresh(force: true);
      announcement = controller.announcementById(id);
    }
    if (!mounted) return;
    if (announcement == null) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const AnnouncementsPage()),
      );
      return;
    }
    await _maybeShowAnnouncement(requestedId: id);
  }

  Future<void> _openNotificationDrama(
    int videoId, {
    required bool fromDownload,
  }) async {
    final downloads = context.read<HgDownloadManager>();
    // After a cold launch the download index may still be restoring.
    try {
      await downloads.restore();
    } catch (_) {
      // An unavailable local index should not block opening online details.
    }
    if (!mounted) return;
    final task = downloads.taskFor(videoId);
    final hasLocalEpisodes = task?.episodes.isNotEmpty == true;
    // A stale download notification should still open the offline library,
    // not make an unexpected network request for a removed download.
    final openDownloads = fromDownload && !hasLocalEpisodes;
    final destination = (videoId, openDownloads);
    if (!_openNotificationDramas.add(destination)) return;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => openDownloads
              ? DownloadsPage(notificationVideoId: videoId)
              : DramaDetailPage(
                  videoId: videoId,
                  downloadTask: hasLocalEpisodes ? task : null,
                ),
        ),
      );
    } finally {
      _openNotificationDramas.remove(destination);
    }
  }

  Future<void> _maybeShowReleaseNotes() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_releaseSeenKey) == HgAppMetadata.versionLabel) return;
    await Future<void>.delayed(const Duration(milliseconds: 650));
    if (!mounted) return;
    await showHgAdaptiveSheetBuilder<void>(
      context,
      childScrollable: true,
      barrierColor: Colors.black.withValues(alpha: 0.4),
      initialSize: 0.62,
      builder: (_) => const HgReleaseNotesSheet(),
    );
    await prefs.setString(_releaseSeenKey, HgAppMetadata.versionLabel);
  }

  Future<void> _maybeCheckUpdate() async {
    final prefs = await SharedPreferences.getInstance();
    final checkedAt = DateTime.tryParse(
      prefs.getString(_updateCheckedKey) ?? '',
    );
    if (checkedAt != null &&
        DateTime.now().difference(checkedAt) < const Duration(hours: 12)) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 1800));
    if (!mounted) return;
    try {
      final result = await HgUpdateService.checkLatest();
      await prefs.setString(
        _updateCheckedKey,
        DateTime.now().toIso8601String(),
      );
      if (mounted && result.hasUpdate) {
        await showHgUpdateResultSheet(context, result, automatic: true);
      }
    } catch (_) {
      // 自动检查失败不打扰启动，用户仍可在设置页手动检查。
    }
  }

  void _select(int index) {
    if (index == _index) return;
    HapticFeedback.selectionClick();
    setState(() {
      _index = index;
      _visited.add(index);
    });
  }

  Widget _body() {
    return IndexedStack(
      index: _index,
      children: List.generate(
        _pages.length,
        (index) => _visited.contains(index)
            ? TickerMode(
                enabled: index == _index,
                child: ExcludeFocus(
                  excluding: index != _index,
                  child: ExcludeSemantics(
                    excluding: index != _index,
                    child: switch (_pages[index]) {
                      ProfilePage() => ProfilePage(active: index == _index),
                      final page => page,
                    },
                  ),
                ),
              )
            : const SizedBox.shrink(),
      ),
    );
  }

  Widget _appShell() {
    return Scaffold(
      key: _appShellKey,
      body: _body(),
      bottomNavigationBar: HgAppBottomBar(
        index: _index,
        items: _items,
        onSelected: _select,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = context.watch<SourceController>();
    if (source.needsManual && !source.isDiscovering && !_sourceSheetShown) {
      _sourceSheetShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showHgAdaptiveSheetBuilder<void>(
          context,
          childScrollable: true,
          barrierColor: Colors.black.withValues(alpha: 0.42),
          initialSize: 0.68,
          maxSize: 0.94,
          builder: (_) => const HgSourceEditorSheet(recovery: true),
        );
      });
    }
    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _index != 0) _select(0);
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 700;
          if (!wide) return _appShell();
          final dark = Theme.of(context).brightness == Brightness.dark;
          return ColoredBox(
            color: dark ? const Color(0xFF050505) : const Color(0xFFE9E9EB),
            child: Center(
              child: Container(
                width: 560,
                height: constraints.maxHeight - 32,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x26000000),
                      blurRadius: 40,
                      offset: Offset(0, 12),
                    ),
                  ],
                ),
                child: _appShell(),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _WebPreviewNotice extends StatelessWidget {
  const _WebPreviewNotice();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: HgColors.orange.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(15),
            ),
            child: const Icon(
              Icons.open_in_new_rounded,
              color: HgColors.orange,
              size: 24,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '这是果幕的网页预览',
            style: TextStyle(
              color: context.hgOnSurface,
              fontSize: 22,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            ' GitHub Pages 仅用于浏览界面预览，不提供播放服务。请前往 GitHub Releases 下载安卓 APK 或未签名 IPA；iOS 安装包需要自行签名。',
            style: TextStyle(
              color: context.hgMuted,
              fontSize: 13,
              height: 1.65,
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: FilledButton.icon(
              onPressed: () async {
                final uri = Uri.tryParse(kHgLatestReleaseUrl);
                if (uri != null) {
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                }
              },
              icon: const Icon(Icons.download_rounded, size: 19),
              label: const Text('前往 Releases 下载'),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: TextButton(
              onPressed: () => Navigator.maybePop(context),
              child: const Text('先看看界面'),
            ),
          ),
        ],
      ),
    );
  }
}

class HgAppBottomBar extends StatelessWidget {
  const HgAppBottomBar({
    super.key,
    required this.index,
    required this.items,
    required this.onSelected,
  });

  final int index;
  final List<(IconData, IconData, String)> items;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.42);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withValues(alpha: dark ? 0.96 : 0.98),
        border: Border(
          top: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.18),
          ),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.28 : 0.05),
            blurRadius: 24,
            offset: const Offset(0, -6),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Material(
          type: MaterialType.transparency,
          child: SizedBox(
            height: 60,
            child: Row(
              children: List.generate(items.length, (itemIndex) {
                final selected = itemIndex == index;
                final item = items[itemIndex];
                return Expanded(
                  child: MergeSemantics(
                    child: Semantics(
                      selected: selected,
                      button: true,
                      child: InkWell(
                        key: ValueKey('hg-nav-item-$itemIndex'),
                        onTap: () => onSelected(itemIndex),
                        borderRadius: BorderRadius.circular(16),
                        splashFactory: NoSplash.splashFactory,
                        focusColor: HgColors.orange.withValues(
                          alpha: dark ? 0.30 : 0.22,
                        ),
                        child: Center(
                          child: AnimatedContainer(
                            key: ValueKey('hg-nav-surface-$itemIndex'),
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                            padding: const EdgeInsets.fromLTRB(10, 4, 10, 5),
                            decoration: BoxDecoration(
                              color: selected
                                  ? HgColors.orange.withValues(
                                      alpha: dark ? 0.16 : 0.1,
                                    )
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 180),
                                  switchInCurve: Curves.easeOutCubic,
                                  transitionBuilder: (child, animation) =>
                                      FadeTransition(
                                        opacity: animation,
                                        child: child,
                                      ),
                                  child: Icon(
                                    selected ? item.$2 : item.$1,
                                    key: ValueKey<bool>(selected),
                                    size: 22,
                                    color: selected ? HgColors.orange : muted,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                AnimatedDefaultTextStyle(
                                  duration: const Duration(milliseconds: 180),
                                  curve: Curves.easeOutCubic,
                                  style: TextStyle(
                                    fontSize: 10,
                                    height: 1,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: selected
                                        ? theme.colorScheme.onSurface
                                        : muted,
                                  ),
                                  child: Text(item.$3),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}
