import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/hg_api.dart';
import '../models/hg_models.dart';
import '../theme/hg_theme.dart';
import '../utils/hg_format.dart' show showHgSnack;
import '../widgets/hg_components.dart';
import 'detail_page.dart';
import 'tag_feed_page.dart';
import 'tags_page.dart';
import '../widgets/hg_pressable.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  static const _historyKey = 'guomu.search.history';
  static Future<void>? _historyWrites;

  static const _resultGridInset = 16.0;
  static const _resultGrid = SliverGridDelegateWithMaxCrossAxisExtent(
    maxCrossAxisExtent: 240,
    crossAxisSpacing: 11,
    mainAxisSpacing: 11,
    childAspectRatio: 0.62,
  );

  final _controller = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _suggestDebouncer = Debouncer(const Duration(milliseconds: 280));
  List<String> _history = const [];
  List<String> _hotWords = const [];
  List<String> _hotTags = const [];
  List<String> _liveSuggestions = const [];
  List<HgVideoCard> _items = const [];
  List<HgVideoCard> _recommended = const [];
  String _submitted = '';
  int _page = 1;
  int _pages = 1;
  int _requestVersion = 0;
  int _historyRevision = 0;
  int _suggestionVersion = 0;
  bool _editing = false;
  bool _discovering = true;
  bool _loading = false;
  bool _loadingMore = false;
  Object? _error;
  Object? _moreError;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _loadHistory();
    _loadDiscovery();
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    _suggestDebouncer.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients || _scroll.position.extentAfter >= 420) return;
    if (!_editing &&
        _moreError == null &&
        _submitted.isNotEmpty &&
        _page < _pages) {
      _search(keyword: _submitted, more: true);
    }
  }

  Future<void> _loadHistory() async {
    final revision = _historyRevision;
    try {
      final pending = _historyWrites;
      if (pending != null) await pending;
      final prefs = await SharedPreferences.getInstance();
      if (!mounted || revision != _historyRevision) return;
      setState(() => _history = prefs.getStringList(_historyKey) ?? const []);
    } catch (_) {
      // Search is still useful when local storage is unavailable.
    }
  }

  Future<void> _loadDiscovery() async {
    try {
      final api = context.read<HgApi>();
      await Future.wait<void>([
        api.hotSearchWords().then<void>((value) {
          if (mounted) setState(() => _hotWords = value);
        }, onError: (_) {}),
        api.hotSearchTags().then<void>((value) {
          if (mounted) setState(() => _hotTags = value);
        }, onError: (_) {}),
        api.homeRecommendationsPage(size: 20).then<void>((value) {
          if (mounted) {
            setState(() => _recommended = value.items.take(8).toList());
          }
        }, onError: (_) {}),
      ]);
    } catch (_) {
      // 热搜失败不影响手动搜索。
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  void _openTag(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TagFeedPage(
          tag: HgTag(
            id: 0,
            name: clean,
            slug: '',
            categoryId: 0,
            categoryName: '热门题材',
          ),
        ),
      ),
    );
  }

  void _openTags() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const TagsPage()));
  }

  void _scheduleSuggestions(String value) {
    final keyword = value.trim();
    final version = ++_suggestionVersion;
    if (keyword.isEmpty) return;
    _suggestDebouncer.run(() async {
      if (!mounted || version != _suggestionVersion) return;
      try {
        final words = await context.read<HgApi>().searchSuggestions(keyword);
        if (mounted && version == _suggestionVersion && _editing) {
          setState(() => _liveSuggestions = words.take(8).toList());
        }
      } catch (_) {
        // 联想词失败时保留普通搜索。
      }
    });
  }

  void _editQuery(String value) {
    ++_requestVersion;
    setState(() {
      _editing = true;
      _loading = false;
      _loadingMore = false;
      _liveSuggestions = const [];
    });
    if (_scroll.hasClients && _scroll.offset != 0) _scroll.jumpTo(0);
    _scheduleSuggestions(value);
  }

  void _clearQuery() {
    _controller.clear();
    ++_requestVersion;
    ++_suggestionVersion;
    setState(() {
      _submitted = '';
      _editing = false;
      _loading = false;
      _loadingMore = false;
      _items = const [];
      _liveSuggestions = const [];
      _error = null;
      _moreError = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _focus.requestFocus();
  }

  Future<void> _saveHistory(String keyword) async {
    final clean = keyword.trim();
    if (clean.isEmpty) return;
    final next = [
      clean,
      ..._history.where((item) => item != clean),
    ].take(10).toList(growable: false);
    _historyRevision++;
    if (mounted) setState(() => _history = next);
    try {
      await _writeHistory(next);
    } catch (_) {
      // A local history write must not interrupt searching.
    }
  }

  Future<void> _clearHistory() async {
    if (_history.isEmpty) return;
    final previous = _history;
    final revision = ++_historyRevision;
    setState(() => _history = const []);
    try {
      await _writeHistory(const []);
    } catch (_) {
      if (!mounted || revision != _historyRevision) return;
      setState(() => _history = previous);
      showHgSnack(context, '搜索记录未能清空，请重试');
    }
  }

  Future<void> _writeHistory(List<String> next) {
    // Clearing disk history must complete before saving a subsequent search,
    // including when the search route is reopened while a write is pending.
    final write = (_historyWrites ?? Future<void>.value()).then((_) async {
      final prefs = await SharedPreferences.getInstance();
      if (next.isEmpty) {
        try {
          if (await prefs.remove(_historyKey)) return;
        } catch (_) {
          // Either result means the caller must not claim deletion succeeded.
        }
        // The legacy preferences API removes its cached copy before disk
        // confirms deletion. Re-read disk before showing the failure.
        await prefs.reload();
        throw StateError('Search history could not be cleared');
      }
      await prefs.setStringList(_historyKey, next);
    });
    late final Future<void> tail;
    tail = write.catchError((Object _) {}).whenComplete(() {
      if (identical(_historyWrites, tail)) _historyWrites = null;
    });
    _historyWrites = tail;
    return write;
  }

  Future<void> _search({String? keyword, bool more = false}) async {
    final text = (keyword ?? _controller.text).trim();
    if (text.isEmpty ||
        (more && (_editing || _loadingMore || _loading || _page >= _pages))) {
      return;
    }
    final keepResults = !more && text == _submitted && _items.isNotEmpty;
    final version = more ? _requestVersion : ++_requestVersion;
    final page = more ? _page + 1 : 1;
    if (!more) {
      ++_suggestionVersion;
      _controller.text = text;
      _controller.selection = TextSelection.collapsed(offset: text.length);
      _focus.unfocus();
      unawaited(_saveHistory(text));
    }
    setState(() {
      if (more) {
        _moreError = null;
        _loadingMore = true;
      } else {
        _loading = true;
        _loadingMore = false;
        _editing = false;
        _submitted = text;
        // Don't replace usable results with a skeleton when refreshing the
        // same query. Keep its pagination state until page one succeeds.
        if (!keepResults) {
          _page = 1;
          _pages = 1;
          _items = const [];
          _moreError = null;
        }
        _liveSuggestions = const [];
        _error = null;
      }
    });
    if (!more && _scroll.hasClients) _scroll.jumpTo(0);
    try {
      final result = await context.read<HgApi>().search(
        text,
        page: page,
        size: 24,
      );
      if (!mounted || version != _requestVersion) return;
      final existingItems = more ? _items : const <HgVideoCard>[];
      final seen = existingItems.map((item) => item.id).toSet();
      final nextItems = [
        ...existingItems,
        ...result.items.where((item) => seen.add(item.id)),
      ];
      setState(() {
        _items = nextItems;
        if (!more) _moreError = null;
        // Some sources repeat the previous page number in their metadata.
        // Keep the cursor moving so a short list cannot reload forever.
        _page = result.pagination.page < page ? page : result.pagination.page;
        _pages = result.pagination.pages;
        _submitted = text;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && version == _requestVersion) _onScroll();
      });
    } catch (error) {
      if (mounted && version == _requestVersion) {
        setState(() {
          if (more) {
            _moreError = error;
          } else {
            _error = error;
          }
        });
      }
    } finally {
      if (mounted && version == _requestVersion) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasSearch = _submitted.isNotEmpty && !_editing;
    final focusOnOpen = switch (theme.platform) {
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      _ => false,
    };
    final screen = Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        titleSpacing: 0,
        leadingWidth: 48,
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.maybePop(context),
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 21),
        ),
        title: TextField(
          controller: _controller,
          focusNode: _focus,
          autofocus: focusOnOpen,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _search(),
          decoration: InputDecoration(
            hintText: '搜索短剧、演员或题材',
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _controller.text.isEmpty
                ? null
                : IconButton(
                    tooltip: '清空搜索',
                    onPressed: _clearQuery,
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
          ),
          onChanged: _editQuery,
        ),
        actions: [
          TextButton(
            onPressed: _controller.text.trim().isEmpty ? null : () => _search(),
            child: const Text('搜索'),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: CustomScrollView(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          if (!hasSearch && _loading == false) ...[
            if (_liveSuggestions.isNotEmpty)
              SliverToBoxAdapter(
                child: _SuggestionSection(
                  words: _liveSuggestions,
                  onTap: (word) => _search(keyword: word),
                ),
              ),
            if (_history.isNotEmpty)
              SliverToBoxAdapter(
                child: _KeywordSection(
                  title: '最近搜索',
                  icon: Icons.history_rounded,
                  words: _history,
                  onTap: (word) => _search(keyword: word),
                  trailing: TextButton(
                    onPressed: _clearHistory,
                    child: const Text('清空'),
                  ),
                ),
              ),
            if (_hotWords.isNotEmpty)
              SliverToBoxAdapter(
                child: _KeywordSection(
                  title: '大家都在搜',
                  icon: Icons.search_rounded,
                  words: _hotWords,
                  onTap: (word) => _search(keyword: word),
                ),
              ),
            if (_hotTags.isNotEmpty)
              SliverToBoxAdapter(
                child: _KeywordSection(
                  title: '热门题材',
                  icon: Icons.local_fire_department_rounded,
                  words: _hotTags,
                  onTap: _openTag,
                  trailing: TextButton(
                    onPressed: _openTags,
                    child: const Text('全部标签'),
                  ),
                ),
              ),
            if (_recommended.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.auto_awesome_rounded,
                        color: HgColors.orange,
                        size: 18,
                      ),
                      const SizedBox(width: 7),
                      const Text(
                        '猜你喜欢',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '精选内容推荐',
                        style: TextStyle(
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: 0.36,
                          ),
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: HgVideoRailCard.heightFor(context, width: 134),
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: _recommended.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 11),
                    itemBuilder: (context, index) {
                      final video = _recommended[index];
                      return HgVideoRailCard(
                        video: video,
                        width: 134,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => DramaDetailPage(
                              videoId: video.id,
                              preloaded: video,
                              feedIds: _recommended
                                  .map((item) => item.id)
                                  .toList(),
                              feedIndex: index,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
            if (_discovering &&
                _hotWords.isEmpty &&
                _hotTags.isEmpty &&
                _recommended.isEmpty &&
                _liveSuggestions.isEmpty)
              const SliverToBoxAdapter(
                child: HgLoading(variant: HgLoadingVariant.list),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 80)),
          ],
          if (_loading && _items.isEmpty)
            const SliverToBoxAdapter(
              child: HgLoading(
                gridDelegate: _resultGrid,
                gridHorizontalInset: _resultGridInset,
              ),
            )
          else if (_error != null && hasSearch && _items.isEmpty)
            SliverToBoxAdapter(
              child: HgErrorState(
                error: _error!,
                onRetry: () => _search(keyword: _submitted),
              ),
            )
          else if (hasSearch) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '「$_submitted」的搜索结果',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    if (_items.isNotEmpty)
                      Text(
                        '${_items.length} 部',
                        style: TextStyle(
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: 0.43,
                          ),
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (_loading)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: LinearProgressIndicator(
                    minHeight: 2,
                    semanticsLabel: '正在刷新搜索结果',
                  ),
                ),
              )
            else if (_error != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Semantics(
                      liveRegion: true,
                      child: TextButton.icon(
                        onPressed: () => _search(keyword: _submitted),
                        icon: const Icon(Icons.refresh_rounded, size: 17),
                        label: const Text('搜索刷新失败，重试'),
                      ),
                    ),
                  ),
                ),
              ),
            if (_items.isEmpty && _page >= _pages)
              SliverToBoxAdapter(
                child: HgEmptyState(
                  icon: Icons.search_off_rounded,
                  title: '没有找到相关内容',
                  message: '换个关键词试试，或到分类剧场逛逛',
                ),
              )
            else if (_items.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  _resultGridInset,
                  0,
                  _resultGridInset,
                  20,
                ),
                sliver: SliverGrid(
                  gridDelegate: _resultGrid,
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final video = _items[index];
                    return HgVideoGridCard(
                      video: video,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => DramaDetailPage(
                            videoId: video.id,
                            preloaded: video,
                            feedIds: _items
                                .map((item) => item.id)
                                .toList(growable: false),
                            feedIndex: index,
                          ),
                        ),
                      ),
                    );
                  }, childCount: _items.length),
                ),
              ),
            if (!_loading)
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 90,
                  child: Center(
                    child: _loadingMore
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : _moreError != null
                        ? TextButton.icon(
                            onPressed: () =>
                                _search(keyword: _submitted, more: true),
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text('加载中断，点此重试'),
                          )
                        : Text(
                            _items.isEmpty || _page < _pages ? '' : '已经到底了',
                            style: TextStyle(
                              color: theme.colorScheme.onSurface.withValues(
                                alpha: 0.34,
                              ),
                              fontSize: 11,
                            ),
                          ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
    return ColoredBox(
      color: theme.scaffoldBackgroundColor,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: screen,
        ),
      ),
    );
  }
}

class _SuggestionSection extends StatelessWidget {
  const _SuggestionSection({required this.words, required this.onTap});

  final List<String> words;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Container(
        decoration: BoxDecoration(
          color: context.hgSurface,
          borderRadius: BorderRadius.circular(13),
        ),
        child: Column(
          children: List.generate(words.length, (index) {
            final word = words[index];
            return HgInkWell(
              onTap: () => onTap(word),
              borderRadius: BorderRadius.vertical(
                top: index == 0 ? const Radius.circular(13) : Radius.zero,
                bottom: index == words.length - 1
                    ? const Radius.circular(13)
                    : Radius.zero,
              ),
              child: SizedBox(
                height: 45,
                child: Row(
                  children: [
                    const SizedBox(width: 13),
                    Icon(
                      Icons.search_rounded,
                      color: context.hgMuted,
                      size: 18,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        word,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.hgOnSurface,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.north_west_rounded,
                      color: context.hgMuted,
                      size: 16,
                    ),
                    const SizedBox(width: 13),
                  ],
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}

class _KeywordSection extends StatelessWidget {
  const _KeywordSection({
    required this.title,
    required this.icon,
    required this.words,
    required this.onTap,
    this.trailing,
  });

  final String title;
  final IconData icon;
  final List<String> words;
  final ValueChanged<String> onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: HgColors.orange, size: 18),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
                ),
              ),
              if (trailing != null) trailing!,
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: words
                .map(
                  (word) => ActionChip(
                    label: Text(word),
                    onPressed: () => onTap(word),
                  ),
                )
                .toList(growable: false),
          ),
        ],
      ),
    );
  }
}
