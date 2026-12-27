import 'package:cached_network_image/cached_network_image.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../models/media_item.dart';
import '../../providers/library_provider.dart';
import '../widgets/cast_device_sheet.dart';
import 'match_screen.dart';

class MediaDetailScreen extends ConsumerWidget {
  const MediaDetailScreen({super.key, required this.item});

  final MediaItem item;

  /// Closes the detail page through the router it was opened with.
  ///
  /// A plain `Navigator.pop` is not reliable here: `/detail` is a top-level
  /// go_router page, and popping the root navigator can unwind the whole
  /// stack (the app's only route), which drops the user straight out of the
  /// app instead of back to the poster wall.
  static void _close(BuildContext context) {
    final router = GoRouter.maybeOf(context);
    if (router != null && router.canPop()) {
      router.pop();
      return;
    }
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allMedia = ref.watch(mediaItemsProvider).valueOrNull ?? [];
    final liveItem = allMedia.where((e) => e.id == item.id).firstOrNull ?? item;

    final relatedEpisodes = (liveItem.mediaType == MediaType.tvEpisode &&
            liveItem.seriesKey.isNotEmpty)
        ? (allMedia
            .where((e) => e.seriesKey == liveItem.seriesKey)
            .toList()
          ..sort((a, b) {
            final s = (a.seasonNumber ?? 1).compareTo(b.seasonNumber ?? 1);
            if (s != 0) return s;
            return (a.episodeNumber ?? 1).compareTo(b.episodeNumber ?? 1);
          }))
        : <MediaItem>[];

    final otherVersions = liveItem.mediaType == MediaType.tvEpisode
        ? <MediaItem>[]
        : allMedia
            .where((e) =>
                e.versionKey == liveItem.versionKey && e.id != liveItem.id)
            .toList();

    final heroImage = liveItem.backdropUrl ?? liveItem.posterUrl;

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 280,
            pinned: true,
            // Explicit leading so the back button goes through go_router
            // instead of a raw Navigator.pop on the root navigator (which
            // can unwind the whole stack and drop the user out of the app).
            leading: IconButton(
              icon: const Icon(Icons.arrow_back_ios_new, size: 18),
              tooltip: '返回',
              onPressed: () => _close(context),
            ),
            actions: [
              IconButton(
                tooltip: '重新匹配',
                icon: const Icon(Icons.auto_fix_high_rounded),
                onPressed: () async {
                  final changed = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => MatchScreen(item: liveItem),
                    ),
                  );
                  if (changed == true && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已应用手动匹配并锁定')),
                    );
                  }
                },
              ),
            ],
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  if (heroImage != null)
                    CachedNetworkImage(imageUrl: heroImage, fit: BoxFit.cover)
                  else
                    Container(color: AppTheme.surfaceElevated),
                  Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black26,
                          Colors.transparent,
                          AppTheme.background,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    liveItem.displayTitle,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  if (liveItem.tagline != null &&
                      liveItem.tagline!.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      liveItem.tagline!,
                      style: const TextStyle(
                        fontSize: 13,
                        fontStyle: FontStyle.italic,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (liveItem.year != null)
                        _MetaTag(label: '${liveItem.year}'),
                      if (liveItem.rating != null && liveItem.rating! > 0)
                        _MetaTag(
                          label:
                              '${_sourceLabel(liveItem)} ${liveItem.rating!.toStringAsFixed(1)}',
                          highlight: true,
                        ),
                      if (liveItem.runtimeMinutes != null &&
                          liveItem.runtimeMinutes! > 0)
                        _MetaTag(label: '${liveItem.runtimeMinutes} 分钟'),
                      if (liveItem.airStatus != null)
                        _MetaTag(label: liveItem.airStatus!),
                      if (liveItem.totalEpisodes != null)
                        _MetaTag(label: '共 ${liveItem.totalEpisodes} 集'),
                      if (liveItem.country != null &&
                          liveItem.country!.isNotEmpty)
                        _MetaTag(label: liveItem.country!),
                      _MetaTag(label: liveItem.qualityLabel),
                      if (liveItem.subtitles.isNotEmpty)
                        _MetaTag(
                          label: '${liveItem.subtitles.length} 条外挂字幕',
                        ),
                      if (!liveItem.scraped)
                        const _MetaTag(label: '未匹配', warning: true),
                    ],
                  ),
                  if (liveItem.genres.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: liveItem.genres
                          .map((g) => _GenreChip(label: g))
                          .toList(),
                    ),
                  ],
                  if (liveItem.castNames.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      '主演：${liveItem.castNames.join(' / ')}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                  if (!liveItem.scraped) ...[
                    const SizedBox(height: 12),
                    _UnmatchedHint(item: liveItem),
                  ],
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () =>
                              context.push('/player', extra: liveItem),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: Text(
                            liveItem.positionMs > 5000 ? '继续播放' : '本地播放',
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            side: const BorderSide(color: AppTheme.accent),
                            foregroundColor: AppTheme.accent,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: () =>
                              showCastDeviceSheet(context, item: liveItem),
                          icon: const Icon(Icons.cast_rounded),
                          label: const Text('投屏到电视'),
                        ),
                      ),
                    ],
                  ),
                  if (liveItem.overview != null &&
                      liveItem.overview!.isNotEmpty) ...[
                    const SizedBox(height: 22),
                    const Text(
                      '剧情简介',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      liveItem.overview!,
                      style: const TextStyle(
                        fontSize: 14,
                        height: 1.6,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                  if (relatedEpisodes.length > 1) ...[
                    const SizedBox(height: 24),
                    Text(
                      '选集 (${relatedEpisodes.length})',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    ...relatedEpisodes.map((ep) {
                      final isCurrent = ep.id == liveItem.id;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: isCurrent
                              ? AppTheme.accent.withValues(alpha: 0.14)
                              : AppTheme.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color:
                                isCurrent ? AppTheme.accent : AppTheme.border,
                          ),
                        ),
                        child: ListTile(
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 10),
                          leading: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: SizedBox(
                              width: 72,
                              height: 44,
                              child: (ep.episodeStillUrl ?? ep.backdropUrl) !=
                                      null
                                  ? CachedNetworkImage(
                                      imageUrl: (ep.episodeStillUrl ??
                                          ep.backdropUrl)!,
                                      fit: BoxFit.cover,
                                    )
                                  : Container(
                                      color: AppTheme.surfaceElevated,
                                      child: const Icon(
                                        Icons.movie_outlined,
                                        size: 18,
                                      ),
                                    ),
                            ),
                          ),
                          title: Text(
                            '${ep.episodeCode} · ${ep.title ?? ep.fileName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13),
                          ),
                          subtitle: ep.positionMs > 0
                              ? LinearProgressIndicator(
                                  value: ep.watchProgress,
                                  minHeight: 3,
                                  color: AppTheme.accent,
                                  backgroundColor: AppTheme.border,
                                )
                              : null,
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.cast_rounded, size: 20),
                                onPressed: () =>
                                    showCastDeviceSheet(context, item: ep),
                              ),
                              IconButton(
                                icon: const Icon(
                                  Icons.play_circle_outline,
                                  color: AppTheme.accent,
                                ),
                                onPressed: () =>
                                    context.push('/player', extra: ep),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                  ],
                  if (otherVersions.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    Text(
                      '其他版本 (${otherVersions.length})',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    ...otherVersions.map((v) {
                      final sizeGb =
                          (v.fileSize / (1024 * 1024 * 1024)).toStringAsFixed(1);
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: AppTheme.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppTheme.border),
                        ),
                        child: ListTile(
                          title: Text(
                            '${v.qualityLabel} · $sizeGb GB',
                            style: const TextStyle(fontSize: 13),
                          ),
                          subtitle: Text(
                            v.fileName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                          trailing: IconButton(
                            icon: const Icon(
                              Icons.play_circle_outline,
                              color: AppTheme.accent,
                            ),
                            onPressed: () =>
                                context.push('/player', extra: v),
                          ),
                        ),
                      );
                    }),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _UnmatchedHint extends StatelessWidget {
  const _UnmatchedHint({required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline, size: 16, color: AppTheme.textSecondary),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '这条没匹配到 TMDB，显示的是文件名。点右上角按钮可以手动选正确的条目。',
              style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

class _GenreChip extends StatelessWidget {
  const _GenreChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.border),
      ),
      child: Text(
        label,
        style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
      ),
    );
  }
}

/// Human label for the provider that produced this match.
String _sourceLabel(MediaItem item) {
  switch (item.metadataSource) {
    case 'bangumi':
      return 'Bangumi';
    case 'tmdb':
      return 'TMDB';
    default:
      return item.tmdbId != null ? 'TMDB' : '评分';
  }
}

class _MetaTag extends StatelessWidget {

  const _MetaTag({
    required this.label,
    this.highlight = false,
    this.warning = false,
  });

  final String label;
  final bool highlight;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final Color base = warning
        ? Colors.redAccent
        : (highlight ? AppTheme.accent : AppTheme.border);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: (highlight || warning)
            ? base.withValues(alpha: 0.18)
            : AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: base),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: (highlight || warning) ? base : AppTheme.textSecondary,
        ),
      ),
    );
  }
}
