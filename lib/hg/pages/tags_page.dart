import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/hg_api.dart';
import '../models/hg_models.dart';
import '../theme/hg_theme.dart';
import '../utils/hg_format.dart';
import '../widgets/hg_components.dart';
import '../widgets/hg_refresh_indicator.dart';
import 'tag_feed_page.dart';
import '../widgets/hg_pressable.dart';

class TagsPage extends StatefulWidget {
  const TagsPage({super.key});

  @override
  State<TagsPage> createState() => _TagsPageState();
}

class _TagsPageState extends State<TagsPage> {
  List<HgTagGroup> _groups = const [];
  List<String> _hotTags = const [];
  int _selectedIndex = 0;
  bool _loading = false;
  Object? _directoryError;
  Object? _hotError;

  bool get _hasAnyTags => _groups.isNotEmpty || _hotTags.isNotEmpty;

  String? get _partialWarning => switch ((_directoryError, _hotError)) {
    (null, null) => null,
    (null, _) => '热门标签暂时无法更新',
    (_, null) => '标签分类暂时无法更新',
    (_, _) => '标签暂时无法更新，已保留上次内容',
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() => _loading = true);
    final api = context.read<HgApi>();
    // Each endpoint can fail independently. Keep the other endpoint's
    // result and any previously loaded content for the failed endpoint.
    final (directory, hot) = await (
      _loadSource(api.tagDirectory),
      _loadSource(api.hotSearchTags),
    ).wait;
    if (!mounted) return;
    setState(() {
      _groups = directory.value?.groups ?? _groups;
      _hotTags = hot.value ?? _hotTags;
      _directoryError = directory.error;
      _hotError = hot.error;
      _loading = false;
      if (_selectedIndex > _groups.length) {
        _selectedIndex = _groups.length;
      }
      if (_selectedIndex == 0 && _hotTags.isEmpty && _groups.isNotEmpty) {
        _selectedIndex = 1;
      }
    });
  }

  Future<({T? value, Object? error})> _loadSource<T>(
    Future<T> Function() load,
  ) async {
    try {
      return (value: await load(), error: null);
    } catch (error) {
      return (value: null, error: error);
    }
  }

  void _openTag(HgTag tag) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => TagFeedPage(tag: tag)));
  }

  void _openTagName(String name) {
    _openTag(
      HgTag(
        id: 0,
        name: name,
        slug: '',
        categoryId: 0,
        categoryName: '热门标签',
        isHot: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final showingHot = _selectedIndex == 0;
    final group = showingHot || _groups.isEmpty
        ? null
        : _groups[_selectedIndex - 1];
    final tags = showingHot
        ? _hotTags
              .map(
                (name) => HgTag(
                  id: 0,
                  name: name,
                  slug: '',
                  categoryId: 0,
                  categoryName: '热门标签',
                  isHot: true,
                ),
              )
              .toList(growable: false)
        : (group?.tags ?? const <HgTag>[]);
    final error = _directoryError ?? _hotError;
    final warning = _hasAnyTags && !_loading ? _partialWarning : null;
    final tabItems = [
      if (_hotError == null || _hotTags.isNotEmpty) (0, '热门'),
      for (var i = 0; i < _groups.length; i++) (i + 1, _groups[i].name),
    ];

    return Scaffold(
      backgroundColor: context.hgSurfaceLow,
      body: HgRefreshIndicator(
        onRefresh: _load,
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(6, top + 4, 18, 10),
                child: Row(
                  children: [
                    IconButton(
                      onPressed: () => Navigator.maybePop(context),
                      icon: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 1),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '标签',
                            style: TextStyle(
                              color: context.hgOnSurface,
                              fontSize: 25,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.7,
                            ),
                          ),
                          SizedBox(height: 3),
                          Text(
                            '按题材发现下一部短剧',
                            style: TextStyle(
                              color: context.hgMuted,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!_loading && tags.isNotEmpty)
                      Text(
                        '${tags.length} 个',
                        style: const TextStyle(
                          color: Color(0xFF9A9A9E),
                          fontSize: 10.5,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (!_loading && tabItems.length > 1)
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 44,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: tabItems.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, index) => _TagCategoryTab(
                      label: tabItems[index].$2,
                      selected: tabItems[index].$1 == _selectedIndex,
                      onTap: () =>
                          setState(() => _selectedIndex = tabItems[index].$1),
                    ),
                  ),
                ),
              ),
            if (warning != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          warning,
                          style: TextStyle(color: context.hgMuted),
                        ),
                      ),
                      TextButton(onPressed: _load, child: const Text('重试')),
                    ],
                  ),
                ),
              ),
            if (_loading && !_hasAnyTags)
              const SliverToBoxAdapter(child: HgLoading())
            else if (error != null && !_hasAnyTags)
              SliverToBoxAdapter(
                child: HgErrorState(error: error, onRetry: _load),
              )
            else ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        showingHot ? '热门标签' : group?.name ?? '全部标签',
                        style: TextStyle(
                          color: context.hgOnSurface,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        showingHot
                            ? '最近被频繁搜索和浏览的题材'
                            : group?.intro ?? '按题材分类浏览短剧',
                        style: TextStyle(
                          color: context.hgMuted,
                          fontSize: 11.5,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (tags.isEmpty)
                const SliverToBoxAdapter(
                  child: HgEmptyState(
                    icon: Icons.sell_outlined,
                    title: '这个分类暂时没有标签',
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                  sliver: SliverGrid.builder(
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                          mainAxisExtent: 62,
                        ),
                    itemCount: tags.length,
                    itemBuilder: (context, index) {
                      final tag = tags[index];
                      return _TagTile(
                        tag: tag,
                        onTap: () =>
                            showingHot ? _openTagName(tag.name) : _openTag(tag),
                      );
                    },
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TagCategoryTab extends StatelessWidget {
  const _TagCategoryTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.circular(100);
    final textColor = selected ? context.hgSurface : context.hgOnSurface;
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? context.hgOnSurface : context.hgSurface,
          borderRadius: borderRadius,
          child: InkWell(
            onTap: onTap,
            borderRadius: borderRadius,
            splashFactory: NoSplash.splashFactory,
            focusColor: textColor.withValues(alpha: 0.22),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              child: Text(
                label,
                style: TextStyle(
                  color: selected ? context.hgSurface : context.hgMuted,
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TagTile extends StatelessWidget {
  const _TagTile({required this.tag, required this.onTap});

  final HgTag tag;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.hgSurface,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: HgInkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              const Text(
                '#',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  tag.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.hgOnSurface,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (tag.hotScore > 0)
                Text(
                  formatCount(tag.hotScore),
                  style: TextStyle(color: context.hgMuted, fontSize: 9),
                )
              else
                Icon(
                  Icons.chevron_right_rounded,
                  color: context.hgMuted,
                  size: 17,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
