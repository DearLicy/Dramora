import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/hg_api.dart';
import '../app_flags.dart';
import '../auth/app_controllers.dart';
import '../models/hg_download_models.dart';
import '../models/hg_models.dart';
import '../theme/hg_theme.dart';
import '../utils/hg_download_manager.dart';
import '../utils/hg_format.dart';
import '../utils/hg_local_history.dart';
import '../widgets/hg_adaptive_sheet.dart';
import '../services/hg_notification_service.dart';
import '../widgets/hg_components.dart';
import '../widgets/hg_refresh_indicator.dart';
import '../widgets/hg_share_sheet.dart';
import '../widgets/secure_cover.dart';
import 'creator_page.dart';
import 'downloads_page.dart';
import 'login_sheet.dart';
import 'short_video_page.dart';
import 'tag_feed_page.dart';
import '../widgets/hg_pressable.dart';

class DramaDetailPage extends StatefulWidget {
  const DramaDetailPage({
    super.key,
    required this.videoId,
    this.preloaded,
    this.feedIds = const [],
    this.feedIndex = 0,
    this.heroTag,
    this.downloadTask,
  });

  final int videoId;
  final HgVideoCard? preloaded;
  final List<int> feedIds;
  final int feedIndex;
  final Object? heroTag;
  final HgDownloadTask? downloadTask;

  @override
  State<DramaDetailPage> createState() => _DramaDetailPageState();
}

class _DramaDetailPageState extends State<DramaDetailPage> {
  HgVideoDetail? _detail;
  HgVideoDetail? _cachedDetail;
  bool _loading = false;
  bool _historyReady = false;
  bool _descriptionExpanded = false;
  HgPlaylistItem? _history;
  Object? _error;
  bool _addingDownload = false;
  bool _favoritePending = false;

  @override
  void initState() {
    super.initState();
    final task = widget.downloadTask;
    if (task != null && task.episodes.isNotEmpty) {
      _cachedDetail = _offlineDetail(task);
    }
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
      _detail ??= _cachedDetail;
    });
    // The saved position is independent of the network metadata.
    final history = _loadLocalHistory();
    try {
      final api = context.read<HgApi>();
      final detail = await (refresh
          ? api.refreshVideo(widget.videoId)
          : api.video(widget.videoId));
      if (mounted) {
        setState(() => _detail = detail);
      }
    } catch (error) {
      if (mounted) {
        if (refresh && _detail != null) {
          setState(() => _error = error);
        } else if (_cachedDetail != null) {
          setState(() {
            _detail = _cachedDetail;
            _error = null;
          });
        } else {
          setState(() => _error = error);
        }
      }
    } finally {
      await history;
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadLocalHistory() async {
    final history = await HgLocalHistory.find(
      widget.videoId,
    ).catchError((Object _) => null);
    if (mounted) {
      setState(() {
        _history = history;
        _historyReady = true;
      });
    }
  }

  HgVideoDetail _offlineDetail(HgDownloadTask task) {
    final episodes = task.episodes.keys.toList()..sort();
    return HgVideoDetail(
      id: task.videoId,
      title: task.title,
      cover: task.localCover.isNotEmpty ? task.localCover : task.cover,
      description: '已缓存到本机，可离线观看。',
      tags: task.tags,
      score: 0,
      episodeCount: episodes.length,
      totalEpisodes: task.totalEpisodes > 0
          ? task.totalEpisodes
          : episodes.length,
      episodes: episodes
          .map((number) => HgEpisode(number: number, title: '第 $number 集'))
          .toList(growable: false),
      author: null,
      isFinished: false,
      isOriginal: false,
    );
  }

  Future<void> _play([int? episode]) async {
    HapticFeedback.selectionClick();
    final detail = _detail;
    final ids = widget.feedIds.isEmpty ? [widget.videoId] : widget.feedIds;
    final safeIndex = ids.indexOf(widget.videoId);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ShortVideoPage(
          videoIds: ids,
          startIndex: safeIndex >= 0 ? safeIndex : widget.feedIndex,
          initialEpisode: episode,
          initialPositionMs: episode == null ? null : 0,
          initialCachedDetail: identical(detail, _cachedDetail) ? detail : null,
          title: detail?.title ?? widget.preloaded?.title ?? '沉浸剧场',
        ),
      ),
    );
    if (!mounted) return;
    await _loadLocalHistory();
  }

  Future<void> _showMoreMenu() async {
    final detail = _detail;
    final title = detail?.title ?? widget.preloaded?.title ?? '短剧';
    final episodeLabel = detail?.episodeLabel ?? '黄果短剧';
    await showHgAdaptiveSheetBuilder<void>(
      context,
      barrierColor: Colors.black.withValues(alpha: 0.38),
      builder: (sheetContext) => Container(
        decoration: BoxDecoration(
          color: sheetContext.hgSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: sheetContext.hgOnSurface,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            episodeLabel,
                            style: TextStyle(
                              color: sheetContext.hgMuted,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              _DetailAction(
                icon: Icons.ios_share_rounded,
                title: '分享短剧',
                onTap: () {
                  Navigator.pop(sheetContext);
                  unawaited(
                    showHgShareSheet(
                      context,
                      title: title,
                      subtitle: episodeLabel,
                      url: '${resolveHgApiBaseUrl()}/video/${widget.videoId}/',
                    ),
                  );
                },
              ),
              _DetailAction(
                icon: Icons.refresh_rounded,
                title: '刷新详情',
                onTap: () {
                  Navigator.pop(sheetContext);
                  unawaited(_load(refresh: true));
                },
              ),
              _DetailAction(
                icon: Icons.play_arrow_rounded,
                title: '从头播放',
                onTap: () {
                  Navigator.pop(sheetContext);
                  _play(1);
                },
              ),
              if (_history != null)
                _DetailAction(
                  icon: Icons.history_toggle_off_rounded,
                  title: '清除本剧观看记录',
                  color: Theme.of(sheetContext).colorScheme.error,
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    try {
                      await HgLocalHistory.remove(widget.videoId);
                    } catch (_) {
                      if (mounted) {
                        showHgSnack(context, '本剧观看记录未能清除，请重试');
                      }
                      return;
                    }
                    if (mounted) {
                      setState(() => _history = null);
                      showHgSnack(context, '本剧观看记录已清除');
                    }
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _cacheAllDrama() async {
    if (_addingDownload) return;
    if (kIsWeb) {
      final download = await showHgConfirmSheet(
        context,
        title: '离线缓存需要果幕 App',
        message: '网页预览仅展示界面。请下载安装包后缓存短剧，离线观看。',
        confirmLabel: '下载安装包',
        cancelLabel: '继续浏览',
      );
      if (download) {
        await launchUrl(
          Uri.parse(kHgLatestReleaseUrl),
          mode: LaunchMode.externalApplication,
        );
      }
      return;
    }
    final detail = _detail;
    if (detail == null) {
      showHgSnack(context, '详情还在加载，请稍后再试');
      return;
    }
    final manager = context.read<HgDownloadManager>();
    final existing = manager.taskFor(detail.id);
    if (existing != null) {
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const DownloadsPage()));
      return;
    }
    setState(() => _addingDownload = true);
    try {
      await HgNotificationService.requestPermissions();
      if (!mounted) return;
      await manager.startDramaDownload(detail);
      if (mounted) showHgSnack(context, '已加入下载队列');
    } catch (error) {
      if (mounted) showHgSnack(context, cleanError(error));
    } finally {
      if (mounted) setState(() => _addingDownload = false);
    }
  }

  Future<void> _toggleFavorite() async {
    if (_favoritePending) return;
    setState(() => _favoritePending = true);
    try {
      await runAuthenticated(context, () async {
        HapticFeedback.mediumImpact();
        await context.read<AuthController>().toggleFavorite(widget.videoId);
        return true;
      });
    } catch (error) {
      if (mounted) showHgSnack(context, cleanError(error));
    } finally {
      if (mounted) setState(() => _favoritePending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final fallback = widget.preloaded;
    final title = detail?.title ?? fallback?.title ?? '短剧详情';
    final cover = detail?.cover ?? fallback?.cover ?? '';
    final theme = Theme.of(context);
    final episodes = detail?.episodes ?? const <HgEpisode>[];
    final historyEpisode = _history?.lastEpisode ?? 0;
    final canResume =
        historyEpisode > 0 &&
        (episodes.isEmpty ||
            episodes.any((episode) => episode.number == historyEpisode));
    final firstEpisode = episodes.isEmpty ? 1 : episodes.first.number;
    final favorite = context.watch<AuthController>().isFavorite(widget.videoId);
    final showRetry = !_loading && detail == null && _error != null;
    final canPlay = _historyReady && detail != null;

    return Scaffold(
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        child: Container(
          key: const ValueKey('hg-detail-action-dock'),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface.withValues(alpha: 0.98),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.28),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: theme.brightness == Brightness.dark ? 0.32 : 0.08,
                ),
                blurRadius: 26,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Row(
            children: [
              OutlinedButton.icon(
                key: const ValueKey('hg-detail-follow'),
                onPressed: _favoritePending ? null : _toggleFavorite,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(56, 50),
                  padding: const EdgeInsets.symmetric(horizontal: 15),
                  foregroundColor: favorite
                      ? HgColors.orange
                      : theme.colorScheme.onSurface,
                  side: BorderSide(
                    color: favorite
                        ? HgColors.orange.withValues(alpha: 0.45)
                        : theme.colorScheme.outlineVariant,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  overlayColor: Colors.transparent,
                ),
                icon: Icon(
                  favorite ? Icons.star_rounded : Icons.star_border_rounded,
                ),
                label: Text(
                  _favoritePending
                      ? '处理中'
                      : favorite
                      ? '已追剧'
                      : '追剧',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  key: ValueKey(
                    showRetry ? 'hg-detail-retry' : 'hg-detail-play',
                  ),
                  onPressed: showRetry
                      ? _load
                      : canPlay
                      ? _play
                      : null,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 50),
                    backgroundColor: HgColors.orange,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  icon: Icon(
                    showRetry
                        ? Icons.refresh_rounded
                        : Icons.play_arrow_rounded,
                    size: 22,
                  ),
                  label: Text(
                    showRetry
                        ? '重试加载'
                        : detail == null
                        ? '加载中…'
                        : canResume
                        ? '继续观看 · 第 $historyEpisode 集'
                        : '立即播放 · 第 $firstEpisode 集',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      body: HgRefreshIndicator(
        onRefresh: () => _load(refresh: true),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverAppBar(
              expandedHeight: 410,
              pinned: true,
              stretch: true,
              backgroundColor: theme.scaffoldBackgroundColor,
              leading: Padding(
                padding: const EdgeInsets.all(8),
                child: Material(
                  color: Colors.black.withValues(alpha: 0.32),
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: IconButton(
                    onPressed: () => Navigator.maybePop(context),
                    icon: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      semanticLabel: '返回',
                      color: Colors.white,
                      size: 19,
                    ),
                  ),
                ),
              ),
              actions: [
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Material(
                    color: Colors.black.withValues(alpha: 0.32),
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: IconButton(
                      onPressed: _showMoreMenu,
                      icon: const Icon(
                        Icons.more_horiz_rounded,
                        semanticLabel: '更多操作',
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
              flexibleSpace: FlexibleSpaceBar(
                stretchModes: const [
                  StretchMode.zoomBackground,
                  StretchMode.blurBackground,
                ],
                background: Stack(
                  fit: StackFit.expand,
                  children: [
                    HgCoverImage(
                      url: cover,
                      title: title,
                      heroTag: widget.heroTag,
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0x44000000),
                            Colors.transparent,
                            Color(0xE6000000),
                          ],
                          stops: [0, 0.5, 1],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 20,
                      right: 20,
                      bottom: 22,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 7,
                                  runSpacing: 6,
                                  children: [
                                    if (fallback?.isOriginal == true ||
                                        detail?.isOriginal == true)
                                      _DetailTag(
                                        text: '独家原创',
                                        color: HgColors.gold,
                                      ),
                                    if (fallback?.isFinished == true ||
                                        detail?.isFinished == true)
                                      const _DetailTag(text: '已完结'),
                                  ],
                                ),
                                const SizedBox(height: 9),
                                Text(
                                  title,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 30,
                                    height: 1.08,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -0.9,
                                    shadows: [
                                      Shadow(
                                        color: Colors.black87,
                                        blurRadius: 12,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if ((detail?.score ?? fallback?.score ?? 0) > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.34),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.12),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.star_rounded,
                                    color: Colors.white,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    (detail?.score ?? fallback!.score)
                                        .toStringAsFixed(1),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_loading && detail == null)
              const SliverToBoxAdapter(
                child: HgLoading(variant: HgLoadingVariant.list),
              )
            else if (_error != null && detail == null)
              SliverToBoxAdapter(
                child: HgErrorState(error: _error!, onRetry: _load),
              )
            else if (detail != null) ...[
              if (_error != null)
                SliverToBoxAdapter(
                  child: TextButton.icon(
                    onPressed: () => _load(refresh: true),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('刷新详情失败，重试'),
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 19, 20, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: HgInkWell(
                              onTap: detail.author == null
                                  ? null
                                  : () => Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                        builder: (_) => CreatorPage(
                                          userId: detail.author!.id,
                                        ),
                                      ),
                                    ),
                              borderRadius: BorderRadius.circular(10),
                              child: Row(
                                children: [
                                  if (detail.author != null) ...[
                                    HgAvatar(
                                      name: detail.author!.name,
                                      url: detail.author!.avatar,
                                      size: 40,
                                    ),
                                    const SizedBox(width: 10),
                                  ],
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          detail.author?.name ?? '黄果短剧',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                        Text(
                                          detail.episodeLabel,
                                          style: TextStyle(
                                            color: theme.colorScheme.onSurface
                                                .withValues(alpha: 0.44),
                                            fontSize: 10.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          _Stat(label: '热度', value: formatCount(detail.hot)),
                          const SizedBox(width: 14),
                          _Stat(
                            label: '收藏',
                            value: formatCount(detail.collectCount),
                          ),
                          const SizedBox(width: 14),
                          _Stat(
                            label: '评论',
                            value: formatCount(detail.commentCount),
                          ),
                        ],
                      ),
                      if (detail.tags.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: detail.tags
                              .map(
                                (tag) => HgTagChip(
                                  label: tag,
                                  compact: true,
                                  onTap: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => TagFeedPage(
                                        tag: HgTag(
                                          id: 0,
                                          name: tag,
                                          slug: '',
                                          categoryId: 0,
                                          categoryName: '题材标签',
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                      ],
                      if (detail.description.isNotEmpty) ...[
                        const SizedBox(height: 21),
                        Row(
                          children: [
                            Text(
                              '剧情简介',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              detail.createdAt,
                              style: TextStyle(
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: 0.35,
                                ),
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          detail.description,
                          maxLines: _descriptionExpanded ? null : 4,
                          overflow: _descriptionExpanded
                              ? null
                              : TextOverflow.ellipsis,
                          style: TextStyle(
                            color: theme.colorScheme.onSurface.withValues(
                              alpha: 0.76,
                            ),
                            fontSize: 13,
                            height: 1.65,
                          ),
                        ),
                        TextButton(
                          onPressed: () => setState(
                            () => _descriptionExpanded = !_descriptionExpanded,
                          ),
                          style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(0, 36),
                          ),
                          child: Text(_descriptionExpanded ? '收起' : '展开简介'),
                        ),
                      ],
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('选集', style: theme.textTheme.titleLarge),
                                const SizedBox(height: 3),
                                Text(
                                  episodes.isEmpty
                                      ? '暂未返回选集'
                                      : '共 ${episodes.length} 集',
                                  style: TextStyle(
                                    color: context.hgMuted,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Consumer<HgDownloadManager>(
                            builder: (context, manager, _) {
                              final task = manager.taskFor(widget.videoId);
                              final label = _addingDownload
                                  ? '正在加入'
                                  : task == null
                                  ? '缓存全集'
                                  : task.isComplete
                                  ? '已缓存'
                                  : task.isDownloading
                                  ? '正在缓存'
                                  : '查看下载';
                              return TextButton.icon(
                                onPressed: _addingDownload
                                    ? null
                                    : _cacheAllDrama,
                                style: TextButton.styleFrom(
                                  foregroundColor: context.hgOnSurface,
                                  overlayColor: Colors.transparent,
                                  minimumSize: const Size(0, 44),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                ),
                                icon: Icon(
                                  task?.isComplete == true
                                      ? Icons.download_done_rounded
                                      : Icons.download_rounded,
                                  size: 19,
                                ),
                                label: Text(label),
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (episodes.isEmpty)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: const Text(
                            '选集信息为空，可直接播放第 1 集。',
                            textAlign: TextAlign.center,
                          ),
                        )
                      else
                        GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 76,
                                mainAxisExtent: 48,
                                crossAxisSpacing: 9,
                                mainAxisSpacing: 9,
                              ),
                          itemCount: episodes.length,
                          itemBuilder: (context, index) {
                            final episode = episodes[index];
                            return Material(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(14),
                              child: HgInkWell(
                                onTap: () => _play(episode.number),
                                borderRadius: BorderRadius.circular(14),
                                child: Center(
                                  child: Text(
                                    '${episode.number}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      const SizedBox(height: 80),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DetailTag extends StatelessWidget {
  const _DetailTag({required this.text, this.color = Colors.white});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: color == Colors.white ? 0.17 : 0.94),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color == Colors.white ? Colors.white : HgColors.ink,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _DetailAction extends StatelessWidget {
  const _DetailAction({
    required this.icon,
    required this.title,
    required this.onTap,
    this.color,
  });

  final IconData icon;
  final String title;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final effective = color ?? Theme.of(context).colorScheme.onSurface;
    return HgInkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(
          children: [
            Icon(icon, color: effective, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: effective,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              color: Color(0xFFB1B1B5),
              size: 19,
            ),
          ],
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          value,
          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
        ),
        Text(
          label,
          style: TextStyle(
            color: Theme.of(
              context,
            ).colorScheme.onSurface.withValues(alpha: 0.4),
            fontSize: 9.5,
          ),
        ),
      ],
    );
  }
}
