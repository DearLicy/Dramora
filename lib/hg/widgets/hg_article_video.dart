import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/hg_api.dart';
import '../app_flags.dart';
import '../utils/hg_player_display.dart';
import 'hg_player_seek_bar.dart';
import 'hg_video_controller.dart';

class HgArticleVideo extends StatefulWidget {
  const HgArticleVideo({super.key, required this.url});

  final String url;

  @override
  State<HgArticleVideo> createState() => _HgArticleVideoState();
}

class _HgArticleVideoState extends State<HgArticleVideo>
    with AutomaticKeepAliveClientMixin {
  static const _preview = kIsWeb && kHgWebPreviewOnly;
  HgVideoController? _controller;
  bool _ready = false;
  bool _failed = false;
  bool _fullscreen = false;
  final _speed = ValueNotifier<double>(1);

  // Rotation changes which ListView children are visible. Keep the controller
  // alive even when the original video scrolls out of the viewport.
  @override
  bool get wantKeepAlive => _fullscreen;

  @override
  void initState() {
    super.initState();
    if (!_preview && widget.url.isNotEmpty) unawaited(_initialize());
  }

  Future<void> _initialize() async {
    final controller = _controller = HgVideoController(
      url: widget.url,
      headers: hgMediaHeaders(),
    );
    try {
      await controller.initialize();
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    _speed.dispose();
    super.dispose();
  }

  Future<void> _openFullscreen() async {
    if (_fullscreen || !_ready) return;
    final controller = _controller!;
    setState(() => _fullscreen = true);
    updateKeepAlive();
    try {
      await Navigator.of(context).push<void>(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) =>
              _FullScreenVideo(controller: controller, speed: _speed),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _fullscreen = false);
        updateKeepAlive();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final unavailable = _preview || widget.url.isEmpty || _failed;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: ColoredBox(
          color: Colors.black,
          child: unavailable
              ? Center(
                  child: Text(
                    _preview
                        ? '请下载果幕客户端观看视频'
                        : _failed
                        ? '视频加载失败'
                        : '视频暂不可用',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                )
              : !_ready
              ? const Center(
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : _fullscreen
              ? const SizedBox.shrink()
              : _ArticlePlayer(
                  controller: _controller!,
                  speed: _speed,
                  onFullscreen: _openFullscreen,
                ),
        ),
      ),
    );
  }
}

class _FullScreenVideo extends StatefulWidget {
  const _FullScreenVideo({required this.controller, required this.speed});

  final HgVideoController controller;
  final ValueNotifier<double> speed;

  @override
  State<_FullScreenVideo> createState() => _FullScreenVideoState();
}

class _FullScreenVideoState extends State<_FullScreenVideo> {
  static const _rotation = EventChannel(
    'com.guomu.huangguo/article_orientation',
  );
  StreamSubscription<dynamic>? _subscription;
  bool _heldLandscape = false;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    unawaited(HgPlayerDisplay.enterLandscape());
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS)) {
      _subscription = _rotation.receiveBroadcastStream().listen(
        (orientation) {
          // Pressing fullscreen while holding the phone upright must not
          // immediately close the player. Wait for a real landscape turn first.
          if (orientation == 'landscape') _heldLandscape = true;
          if (_heldLandscape && orientation == 'portrait') _exit();
        },
        onError: (Object _) {
          // Unsupported sensors still have both manual exits and system back.
        },
      );
    }
  }

  void _exit() {
    if (!mounted || _leaving || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _leaving = true;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    unawaited(HgPlayerDisplay.reset());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SizedBox.expand(
        child: _ArticlePlayer(
          controller: widget.controller,
          speed: widget.speed,
          fullscreen: true,
          onFullscreen: _exit,
        ),
      ),
    );
  }
}

class _ArticlePlayer extends StatefulWidget {
  const _ArticlePlayer({
    required this.controller,
    required this.speed,
    required this.onFullscreen,
    this.fullscreen = false,
  });

  final HgVideoController controller;
  final ValueNotifier<double> speed;
  final VoidCallback onFullscreen;
  final bool fullscreen;

  @override
  State<_ArticlePlayer> createState() => _ArticlePlayerState();
}

class _ArticlePlayerState extends State<_ArticlePlayer> {
  bool _scrubbing = false;
  bool _seeking = false;
  Duration _scrubPosition = Duration.zero;

  void _scrub(double value) {
    setState(() {
      _scrubbing = true;
      _scrubPosition = widget.controller.duration * value.clamp(0.0, 1.0);
    });
  }

  Future<void> _finishScrubbing(double value) async {
    final target = widget.controller.duration * value.clamp(0.0, 1.0);
    setState(() {
      _scrubbing = false;
      _scrubPosition = target;
      _seeking = true;
    });
    try {
      await widget.controller.seekTo(target);
    } finally {
      if (mounted) setState(() => _seeking = false);
    }
  }

  Future<void> _cycleSpeed() async {
    const speeds = [1.0, 1.25, 1.5, 2.0];
    final index = speeds.indexOf(widget.speed.value);
    widget.speed.value = speeds[(index + 1) % speeds.length];
    await widget.controller.setPlaybackSpeed(widget.speed.value);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final fullscreen = widget.fullscreen;
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: controller.toggle,
          child: controller.buildView(),
        ),
        if (fullscreen)
          Positioned(
            top: 0,
            left: 0,
            child: SafeArea(
              child: IconButton(
                tooltip: '返回文章',
                onPressed: widget.onFullscreen,
                icon: const Icon(
                  Icons.arrow_back_ios_new_rounded,
                  color: Colors.white,
                  size: 22,
                  shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
                ),
              ),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black54],
              ),
            ),
            child: SafeArea(
              top: false,
              left: fullscreen,
              right: fullscreen,
              bottom: fullscreen,
              minimum: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: AnimatedBuilder(
                animation: controller,
                builder: (context, _) => Row(
                  children: [
                    IconButton(
                      tooltip: controller.isPlaying ? '暂停' : '播放',
                      onPressed: controller.toggle,
                      icon: Icon(
                        controller.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: fullscreen ? 30 : 26,
                      ),
                    ),
                    Expanded(
                      child: HgPlayerSeekBar(
                        position: (_scrubbing || _seeking)
                            ? _scrubPosition
                            : controller.position,
                        duration: controller.duration,
                        scrubbing: _scrubbing,
                        seeking: _seeking,
                        buffered: controller.bufferedPosition,
                        showTimeLabels: fullscreen,
                        onScrubStart: _scrub,
                        onScrubUpdate: _scrub,
                        onScrubEnd: _finishScrubbing,
                      ),
                    ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _cycleSpeed,
                      child: SizedBox.square(
                        dimension: 44,
                        child: Center(
                          child: ValueListenableBuilder<double>(
                            valueListenable: widget.speed,
                            builder: (_, speed, _) => Text(
                              '${speed}x',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: fullscreen ? '退出全屏' : '全屏播放',
                      onPressed: widget.onFullscreen,
                      icon: Icon(
                        fullscreen
                            ? Icons.fullscreen_exit_rounded
                            : Icons.fullscreen_rounded,
                        color: Colors.white,
                        size: fullscreen ? 28 : 24,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
