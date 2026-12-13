import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../models/media_item.dart';
import '../../providers/library_provider.dart';
import '../../services/scraper/tmdb_service.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  String _searchQuery = '';
  String? _genreFilter;

  Future<void> _runSync() async {
    final report = await ref.read(sourcesProvider.notifier).syncAllSources();
    if (!mounted) return;
    _showReport(report);
  }

  void _showReport(SyncReport report) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(report.summary),
        duration: const Duration(seconds: 6),
        action: report.failures.isEmpty
            ? null
            : SnackBarAction(
                label: '查看 ${report.failures.length} 条未匹配',
                onPressed: () => _showFailures(report),
              ),
      ),
    );
  }

  void _showFailures(SyncReport report) {
    showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('未匹配文件'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: report.failures.length,
              itemBuilder: (context, index) {
                final failure = report.failures[index];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        failure.fileName,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      Text(
                        failure.reason,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('知道了'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final mediaAsync = ref.watch(mediaItemsProvider);
    final syncStatus = ref.watch(syncStatusProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('LuminaCast 媒体库'),
        actions: [
          IconButton(
            icon: const Icon(Icons.sync_rounded),
            tooltip: '扫描 WebDAV 媒体库',
            onPressed: syncStatus != null ? null : _runSync,
          ),
        ],
      ),
      body: Column(
        children: [
          if (syncStatus != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              color: AppTheme.accent.withValues(alpha: 0.14),
              child: Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      syncStatus,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
            child: TextField(
              onChanged: (v) => setState(() => _searchQuery = v.trim()),
              decoration: const InputDecoration(
                hintText: '搜索电影、剧集或文件名...',
                prefixIcon: Icon(Icons.search, size: 20),
                isDense: true,
                contentPadding: EdgeInsets.symmetric(vertical: 10),
              ),
            ),
          ),
          Expanded(
            child: mediaAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Center(child: Text('加载失败: $err')),
              data: (items) {
                if (items.isEmpty) {
                  return _EmptyLibraryState(
                    onGoSettings: () => context.go('/settings'),
                    onGoFiles: () => context.go('/files'),
                  );
                }

                final searched = _searchQuery.isEmpty
                    ? items
                    : items.where((item) {
                        final q = _searchQuery.toLowerCase();
                        return item.displayTitle.toLowerCase().contains(q) ||
                            item.fileName.toLowerCase().contains(q);
                      }).toList();

                final allGenres = <String>{};
                for (final item in searched) {
                  allGenres.addAll(item.genres);
                }
                final genreList = allGenres.toList()..sort();

                final filtered = (_genreFilter == null)
                    ? searched
                    : searched
                        .where((e) => e.genres.contains(_genreFilter))
                        .toList();

                final continueWatching = filtered
                    .where((e) => e.positionMs > 0 && e.watchProgress < 0.95)
                    .take(10)
                    .toList();

                // Different encodes of the same movie collapse into one card.
                final movieGroups = <String, List<MediaItem>>{};
                for (final movie
                    in filtered.where((e) => e.mediaType != MediaType.tvEpisode)) {
                  movieGroups.putIfAbsent(movie.versionKey, () => []).add(movie);
                }
                final movies = movieGroups.values.map((e) => e.first).toList();

                // Episodes group by TMDB id so a single failed match cannot
                // split one show into two cards.
                final seriesMap = <String, List<MediaItem>>{};
                for (final ep
                    in filtered.where((e) => e.mediaType == MediaType.tvEpisode)) {
                  seriesMap.putIfAbsent(ep.seriesKey, () => []).add(ep);
                }

                return RefreshIndicator(
                  onRefresh: _runSync,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    children: [
                      if (genreList.isNotEmpty)
                        _GenreFilterRow(
                          genres: genreList,
                          selected: _genreFilter,
                          onSelect: (genre) =>
                              setState(() => _genreFilter = genre),
                        ),
                      if (continueWatching.isNotEmpty) ...[
                        const _SectionHeader(title: '继续观看'),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 156,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: continueWatching.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(width: 12),
                            itemBuilder: (context, idx) {
                              return _ContinueCard(item: continueWatching[idx]);
                            },
                          ),
                        ),
                        const SizedBox(height: 22),
                      ],
                      if (movies.isNotEmpty) ...[
                        _SectionHeader(title: '电影 (${movies.length})'),
                        const SizedBox(height: 10),
                        _PosterGrid(items: movies),
                        const SizedBox(height: 22),
                      ],
                      if (seriesMap.isNotEmpty) ...[
                        _SectionHeader(title: '电视剧 (${seriesMap.length})'),
                        const SizedBox(height: 10),
                        _PosterGrid(
                          items: seriesMap.values.map((eps) {
                            eps.sort((a, b) {
                              final sCmp = (a.seasonNumber ?? 1)
                                  .compareTo(b.seasonNumber ?? 1);
                              if (sCmp != 0) return sCmp;
                              return (a.episodeNumber ?? 1)
                                  .compareTo(b.episodeNumber ?? 1);
                            });
                            return eps.first;
                          }).toList(),
                          isSeriesCard: true,
                        ),
                      ],
                      if (movies.isEmpty && seriesMap.isEmpty) ...[
                        const SizedBox(height: 60),
                        const Center(
                          child: Text(
                            '当前筛选条件下没有内容',
                            style: TextStyle(color: AppTheme.textSecondary),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _GenreFilterRow extends StatelessWidget {
  const _GenreFilterRow({
    required this.genres,
    required this.selected,
    required this.onSelect,
  });

  final List<String> genres;
  final String? selected;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 38,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          _chip(context, '全部', selected == null, () => onSelect(null)),
          ...genres.map(
            (g) => _chip(context, g, selected == g, () => onSelect(g)),
          ),
        ],
      ),
    );
  }

  Widget _chip(
    BuildContext context,
    String label,
    bool active,
    VoidCallback onTap,
  ) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: active
                ? AppTheme.accent.withValues(alpha: 0.18)
                : AppTheme.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: active ? AppTheme.accent : AppTheme.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: active ? AppTheme.accent : AppTheme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        color: AppTheme.textPrimary,
      ),
    );
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.item});
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final bgUrl = item.backdropUrl ?? item.posterUrl;
    return GestureDetector(
      onTap: () => context.push('/detail', extra: item),
      child: SizedBox(
        width: 220,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                children: [
                  SizedBox(
                    width: 220,
                    height: 120,
                    child: bgUrl != null
                        ? CachedNetworkImage(
                            imageUrl: bgUrl,
                            fit: BoxFit.cover,
                          )
                        : Container(
                            color: AppTheme.surfaceElevated,
                            child: const Icon(Icons.movie, size: 36),
                          ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: item.watchProgress,
                      minHeight: 4,
                      backgroundColor: Colors.black54,
                      color: AppTheme.accent,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              item.displayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: AppTheme.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PosterGrid extends StatelessWidget {
  const _PosterGrid({required this.items, this.isSeriesCard = false});
  final List<MediaItem> items;
  final bool isSeriesCard;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: items.length,
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 145,
        mainAxisSpacing: 14,
        crossAxisSpacing: 12,
        childAspectRatio: 0.56,
      ),
      itemBuilder: (context, index) {
        final item = items[index];
        final title = isSeriesCard
            ? (item.seriesName ?? item.displayTitle)
            : (item.title ?? item.fileName);

        return GestureDetector(
          onTap: () => context.push('/detail', extra: item),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (item.posterUrl != null)
                        CachedNetworkImage(
                          imageUrl: item.posterUrl!,
                          fit: BoxFit.cover,
                        )
                      else
                        Container(
                          color: AppTheme.surfaceElevated,
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(
                                Icons.movie_creation_outlined,
                                size: 30,
                                color: AppTheme.textSecondary,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                item.extension.toUpperCase(),
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (item.rating != null && item.rating! > 0)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              item.rating!.toStringAsFixed(1),
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.accent,
                              ),
                            ),
                          ),
                        ),
                      if (!item.scraped)
                        Positioned(
                          bottom: 6,
                          left: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.redAccent.withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              '未匹配',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: AppTheme.textPrimary,
                ),
              ),
              if (item.year != null)
                Text(
                  '${item.year}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppTheme.textSecondary,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _EmptyLibraryState extends StatelessWidget {
  const _EmptyLibraryState({
    required this.onGoSettings,
    required this.onGoFiles,
  });

  final VoidCallback onGoSettings;
  final VoidCallback onGoFiles;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: AppTheme.accent.withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.video_library_rounded,
                size: 44,
                color: AppTheme.accent,
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              '还没有导入 WebDAV 影片',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: AppTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              '添加你的 NAS / Alist / 网盘 WebDAV 地址，即可自动刮削海报并一键投屏到电视。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: AppTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 22),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FilledButton.icon(
                  onPressed: onGoSettings,
                  icon: const Icon(Icons.add_link),
                  label: const Text('添加 WebDAV 源'),
                ),
                const SizedBox(width: 12),
                OutlinedButton(
                  onPressed: onGoFiles,
                  child: const Text('浏览文件'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
