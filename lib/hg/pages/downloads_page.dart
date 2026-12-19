import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:provider/provider.dart';

import '../models/hg_download_models.dart';
import '../models/hg_models.dart';
import '../theme/hg_theme.dart';
import '../utils/hg_download_manager.dart';
import '../utils/hg_format.dart';
import '../widgets/hg_adaptive_sheet.dart';
import '../widgets/hg_components.dart';
import '../widgets/secure_cover.dart';
import 'detail_page.dart';
import '../widgets/hg_pressable.dart';

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key, this.notificationVideoId});

  final int? notificationVideoId;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  Future<void>? _initialRestore;
  bool _checkingUpdates = false;
  bool _clearingDownloads = false;

  @override
  void initState() {
    super.initState();
    final manager = context.read<HgDownloadManager>();
    // Reopening an already restored library should not paint a loading frame.
    if (!manager.localIndexReady) _initialRestore = manager.restore();
  }

  Future<void> _checkUpdates() async {
    if (_checkingUpdates) return;
    setState(() => _checkingUpdates = true);
    try {
      final result = await context
          .read<HgDownloadManager>()
          .checkForUpdatesWithResult();
      if (!mounted) return;
      final message = switch (result) {
        (:final checked, :final failed) when checked > 0 && failed > 0 =>
          '已检查 $checked 部，$failed 部短剧检查失败，请重试',
        (:final failed, checked: 0) when failed > 0 => '$failed 部短剧检查失败，请重试',
        (checked: 0, failed: 0) => '暂无可检查的短剧',
        _ => '已检查追更',
      };
      showHgSnack(context, message);
    } catch (_) {
      if (mounted) showHgSnack(context, '检查追更暂不可用，请重试');
    } finally {
      if (mounted) setState(() => _checkingUpdates = false);
    }
  }

  Future<void> _clearDownloads(HgDownloadManager manager) async {
    if (_clearingDownloads) return;
    setState(() => _clearingDownloads = true);
    try {
      final confirmed = await showHgConfirmSheet(
        context,
        title: '清除全部缓存？',
        message: '会删除已下载的所有短剧文件和本地封面，不影响账号和历史。',
        confirmLabel: '清除全部',
        destructive: true,
        icon: Icons.delete_outline_rounded,
      );
      if (!confirmed || !mounted) return;
      await manager.clear();
    } catch (_) {
      if (mounted) showHgSnack(context, '清空下载失败，请重试');
    } finally {
      if (mounted) setState(() => _clearingDownloads = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<HgDownloadManager>();
    final initialRestore = _initialRestore;
    if (initialRestore == null) return _buildLibrary(context, manager);
    return FutureBuilder<void>(
      future: initialRestore,
      builder: (context, snapshot) {
        // Choose the initial tab only after the local index is ready. An
        // in-progress restore doesn't mean the library has no cached dramas.
        if (snapshot.connectionState == ConnectionState.done &&
            !snapshot.hasError) {
          return _buildLibrary(context, manager);
        }
        return Scaffold(
          backgroundColor: context.hgSurfaceLow,
          appBar: AppBar(title: const Text('我的下载')),
          body: snapshot.hasError
              ? const HgEmptyState(
                  icon: Icons.error_outline_rounded,
                  title: '无法读取下载记录',
                  message: '请重启应用后再试。',
                )
              : const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 12),
                      Text('正在读取本地下载'),
                    ],
                  ),
                ),
        );
      },
    );
  }

  Widget _buildLibrary(BuildContext context, HgDownloadManager manager) {
    final tasks = manager.tasks;
    final notificationVideoId = widget.notificationVideoId;
    final downloading = tasks
        .where((task) => !task.isComplete)
        .toList(growable: false);
    final downloaded = tasks
        .where((task) => task.isComplete)
        .toList(growable: false);
    return DefaultTabController(
      length: 2,
      initialIndex: downloading.isEmpty && downloaded.isNotEmpty ? 1 : 0,
      child: Scaffold(
        backgroundColor: context.hgSurfaceLow,
        appBar: AppBar(
          title: const Text('我的下载'),
          actions: [
            if (!kIsWeb)
              IconButton(
                tooltip: '检查追更',
                onPressed: _checkingUpdates ? null : _checkUpdates,
                icon: _checkingUpdates
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          semanticsLabel: '正在检查追更',
                        ),
                      )
                    : const Icon(Icons.sync_rounded),
              ),
            if (tasks.isNotEmpty)
              TextButton(
                onPressed: _clearingDownloads
                    ? null
                    : () => _clearDownloads(manager),
                child: Text(_clearingDownloads ? '处理中…' : '清空'),
              ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: '下载中'),
              Tab(text: '已下载'),
            ],
          ),
        ),
        body: Column(
          children: [
            if (notificationVideoId != null &&
                manager.taskFor(notificationVideoId) == null)
              MaterialBanner(
                content: Semantics(
                  liveRegion: true,
                  child: const Text('通知对应的下载记录已不存在'),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            DramaDetailPage(videoId: notificationVideoId),
                      ),
                    ),
                    child: const Text('查看原短剧'),
                  ),
                ],
              ),
            Expanded(
              child: TabBarView(
                children: [
                  _DownloadTaskList(
                    tasks: downloading,
                    manager: manager,
                    emptyTitle: '没有进行中的下载',
                    emptyMessage: '在短剧详情页点击“缓存全集”，这里会显示下载进度。',
                  ),
                  _DownloadTaskList(
                    tasks: downloaded,
                    manager: manager,
                    emptyTitle: '还没有已下载短剧',
                    emptyMessage: '缓存完成的内容会出现在这里，离线也可以继续观看。',
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DownloadTaskList extends StatelessWidget {
  const _DownloadTaskList({
    required this.tasks,
    required this.manager,
    required this.emptyTitle,
    required this.emptyMessage,
  });

  final List<HgDownloadTask> tasks;
  final HgDownloadManager manager;
  final String emptyTitle;
  final String emptyMessage;

  @override
  Widget build(BuildContext context) {
    if (tasks.isEmpty) {
      return HgEmptyState(
        icon: Icons.download_for_offline_outlined,
        title: emptyTitle,
        message: emptyMessage,
      );
    }
    return ListView.separated(
      key: PageStorageKey<String>(emptyTitle),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 30),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final task = tasks[index];
        return _SwipeDeleteTile(
          key: ValueKey('hg-download-swipe-${task.videoId}'),
          deleteKey: ValueKey('hg-download-delete-${task.videoId}'),
          onDelete: () async {
            final confirmed = await showHgConfirmSheet(
              context,
              title: '删除这部短剧的下载？',
              message: '会删除「${task.title}」的本地离线文件，不影响观看记录。',
              confirmLabel: '删除下载',
              destructive: true,
              icon: Icons.delete_outline_rounded,
            );
            if (confirmed && context.mounted) {
              await manager.remove(task.videoId);
            }
          },
          child: _DownloadTile(
            task: task,
            manager: manager,
            onOpen: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => DramaDetailPage(
                  videoId: task.videoId,
                  preloaded: HgVideoCard(
                    id: task.videoId,
                    title: task.title,
                    cover: task.localCover.isNotEmpty
                        ? task.localCover
                        : task.cover,
                    description: '已缓存到本机，可离线观看。',
                    tags: task.tags,
                    episodeCount: task.episodes.length,
                    totalEpisodes: task.totalEpisodes,
                  ),
                  downloadTask: task,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SwipeDeleteTile extends StatefulWidget {
  const _SwipeDeleteTile({
    super.key,
    required this.child,
    required this.onDelete,
    required this.deleteKey,
  });

  final Widget child;
  final Future<void> Function() onDelete;
  final Key deleteKey;

  @override
  State<_SwipeDeleteTile> createState() => _SwipeDeleteTileState();
}

class _SwipeDeleteTileState extends State<_SwipeDeleteTile> {
  static const double _actionWidth = 88;
  double _offset = 0;
  bool _open = false;

  void _onDragUpdate(DragUpdateDetails details) {
    setState(() {
      _offset = (_offset + details.delta.dx).clamp(-_actionWidth, 0.0);
    });
  }

  void _onDragEnd(DragEndDetails details) {
    final shouldOpen =
        details.primaryVelocity != null && details.primaryVelocity! < -240 ||
        _offset < -_actionWidth / 2;
    _setOpen(shouldOpen);
  }

  void _setOpen(bool open) {
    setState(() {
      _open = open;
      _offset = open ? -_actionWidth : 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Stack(
        children: [
          Positioned.fill(
            child: Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                width: _actionWidth,
                child: ExcludeSemantics(
                  excluding: !_open,
                  child: ExcludeFocus(
                    excluding: !_open,
                    child: IgnorePointer(
                      ignoring: !_open,
                      child: Material(
                        color: const Color(0xFFE5484D),
                        child: InkWell(
                          key: widget.deleteKey,
                          onTap: () async {
                            await widget.onDelete();
                            if (mounted) _setOpen(false);
                          },
                          child: const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.delete_outline_rounded,
                                color: Colors.white,
                              ),
                              SizedBox(height: 4),
                              Text(
                                '删除',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Transform.translate(
            offset: Offset(_offset, 0),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: _onDragUpdate,
              onHorizontalDragEnd: _onDragEnd,
              child: Semantics(
                customSemanticsActions: {
                  CustomSemanticsAction(
                    label: _open ? '关闭删除按钮' : '显示删除按钮',
                  ): () =>
                      _setOpen(!_open),
                },
                child: ExcludeSemantics(
                  excluding: _open,
                  child: ExcludeFocus(
                    excluding: _open,
                    child: IgnorePointer(ignoring: _open, child: widget.child),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DownloadTile extends StatelessWidget {
  const _DownloadTile({
    required this.task,
    required this.manager,
    required this.onOpen,
  });

  final HgDownloadTask task;
  final HgDownloadManager manager;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final downloaded = task.episodes.length;
    final total = task.totalEpisodes > 0 ? task.totalEpisodes : downloaded;
    final progress = task.isDownloading
        ? task.progress.clamp(0.0, 1.0)
        : total > 0
        ? (downloaded / total).clamp(0.0, 1.0)
        : 0.0;
    final currentReceived = (task.receivedBytes - task.downloadedBytes).clamp(
      0,
      task.receivedBytes,
    );
    final currentTotal = (task.totalBytes - task.downloadedBytes).clamp(
      0,
      task.totalBytes,
    );
    final statusText = switch (task.state) {
      '排队中' => '排队中 · 等待前序任务',
      '等待恢复' => '等待恢复下载',
      '已暂停' => task.lastError.isEmpty ? '已暂停' : '已暂停 · 可继续下载',
      _ when task.isDownloading =>
        '${task.state} · ${formatSpeed(task.speedBytesPerSecond)}',
      _ => '${task.state} · 已缓存 $downloaded/$total 集',
    };
    final bytesText = task.isDownloading
        ? currentTotal > 0
              ? '本集 ${formatBytes(currentReceived)} / ${formatBytes(currentTotal)}'
              : '已下载 ${formatBytes(task.receivedBytes)}'
        : formatBytes(task.downloadedBytes);
    final etaText =
        task.isDownloading &&
            task.speedBytesPerSecond > 0 &&
            task.totalBytes > task.receivedBytes
        ? '剩余 ${_formatEta((task.totalBytes - task.receivedBytes) ~/ task.speedBytesPerSecond)}'
        : null;
    return Material(
      color: context.hgSurface,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: HgInkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 70,
                  height: 96,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      HgCoverImage(
                        url: task.localCover.isNotEmpty
                            ? task.localCover
                            : task.cover,
                        title: task.title,
                      ),
                      if (task.isComplete)
                        Positioned(
                          right: 5,
                          bottom: 5,
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              color: Color(0xE6FF6B3D),
                              shape: BoxShape.circle,
                            ),
                            child: const Padding(
                              padding: EdgeInsets.all(3),
                              child: Icon(
                                Icons.check_rounded,
                                size: 12,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.hgOnSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      statusText,
                      style: TextStyle(
                        color: task.isDownloading
                            ? HgColors.orange
                            : context.hgMuted,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 9),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 5,
                        backgroundColor: context.hgSurfaceMuted,
                        color: HgColors.orange,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            bytesText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.hgMuted,
                              fontSize: 10.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            etaText ?? (task.autoUpdate ? '自动缓存新集' : '仅保留当前缓存'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              color: context.hgMuted,
                              fontSize: 10.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        Switch(
                          value: task.autoUpdate,
                          onChanged: (value) =>
                              manager.setAutoUpdate(task.videoId, value),
                        ),
                        const Spacer(),
                        if (task.state == '已暂停' || task.state == '部分缓存')
                          _DownloadResumeButton(
                            manager: manager,
                            videoId: task.videoId,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DownloadResumeButton extends StatefulWidget {
  const _DownloadResumeButton({required this.manager, required this.videoId});

  final HgDownloadManager manager;
  final int videoId;

  @override
  State<_DownloadResumeButton> createState() => _DownloadResumeButtonState();
}

class _DownloadResumeButtonState extends State<_DownloadResumeButton> {
  bool _resuming = false;

  Future<void> _resume() async {
    if (_resuming) return;
    setState(() => _resuming = true);
    try {
      await widget.manager.resumeDownload(widget.videoId);
    } catch (error) {
      if (mounted) showHgSnack(context, cleanError(error));
    } finally {
      if (mounted) setState(() => _resuming = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: ValueKey('hg-download-resume-${widget.videoId}'),
      tooltip: _resuming ? '正在恢复下载' : '继续下载',
      // Keep consuming taps while waiting so they don't open the parent card.
      onPressed: _resume,
      icon: _resuming
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.refresh_rounded, size: 20),
    );
  }
}

String _formatEta(int seconds) {
  if (seconds <= 0) return '即将完成';
  if (seconds < 60) return '$seconds 秒';
  final minutes = (seconds / 60).ceil();
  if (minutes < 60) return '$minutes 分钟';
  final hours = (minutes / 60).floor();
  final rest = minutes % 60;
  return rest == 0 ? '$hours 小时' : '$hours 小时 $rest 分';
}
