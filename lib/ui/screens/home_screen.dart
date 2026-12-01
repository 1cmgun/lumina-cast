import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../models/media_item.dart';
import '../../providers/library_provider.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  String _searchQuery = '';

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
            onPressed: syncStatus != null
                ? null
                : () async {
                    await ref.read(sourcesProvider.notifier).syncAllSources();
                  },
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

                final filtered = _searchQuery.isEmpty
                    ? items
                    : items.where((item) {
                        final q = _searchQuery.toLowerCase();
                        return item.displayTitle.toLowerCase().contains(q) ||
                            item.fileName.toLowerCase().contains(q);
                      }).toList();

                final continueWatching = filtered
                    .where((e) => e.positionMs > 0 && e.watchProgress < 0.95)
                    .take(10)
                    .toList();

                final movies = filtered
                    .where((e) => e.mediaType != MediaType.tvEpisode)
                    .toList();

                final seriesMap = <String, List<MediaItem>>{};
                for (final ep in filtered
                    .where((e) => e.mediaType == MediaType.tvEpisode)) {
                  final key = ep.seriesName ?? ep.title ?? ep.fileName;
                  seriesMap.putIfAbsent(key, () => []).add(ep);
                }

                return RefreshIndicator(
                  onRefresh: () =>
                      ref.read(sourcesProvider.notifier).syncAllSources(),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    children: [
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
