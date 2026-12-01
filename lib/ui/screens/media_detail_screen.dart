import 'package:cached_network_image/cached_network_image.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../models/media_item.dart';
import '../../providers/library_provider.dart';
import '../widgets/cast_device_sheet.dart';

class MediaDetailScreen extends ConsumerWidget {
  const MediaDetailScreen({super.key, required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allMedia = ref.watch(mediaItemsProvider).valueOrNull ?? [];
    final liveItem = allMedia.where((e) => e.id == item.id).firstOrNull ?? item;

    final relatedEpisodes = (liveItem.mediaType == MediaType.tvEpisode &&
            liveItem.seriesName != null)
        ? (allMedia
            .where((e) => e.seriesName == liveItem.seriesName)
            .toList()
          ..sort((a, b) {
            final s = (a.seasonNumber ?? 1).compareTo(b.seasonNumber ?? 1);
            if (s != 0) return s;
            return (a.episodeNumber ?? 1).compareTo(b.episodeNumber ?? 1);
          }))
        : <MediaItem>[];

    final heroImage = liveItem.backdropUrl ?? liveItem.posterUrl;

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 280,
            pinned: true,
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
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (liveItem.year != null)
                        _MetaTag(label: '${liveItem.year}'),
                      if (liveItem.rating != null && liveItem.rating! > 0)
                        _MetaTag(
                          label: 'TMDB ${liveItem.rating!.toStringAsFixed(1)}',
                          highlight: true,
                        ),
                      _MetaTag(label: liveItem.extension.toUpperCase()),
                      if (liveItem.subtitles.isNotEmpty)
                        _MetaTag(
                          label: '${liveItem.subtitles.length} 条外挂字幕',
                        ),
                    ],
                  ),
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
                            color: isCurrent
                                ? AppTheme.accent
                                : AppTheme.border,
                          ),
                        ),
                        child: ListTile(
                          title: Text(
                            'S${(ep.seasonNumber ?? 1).toString().padLeft(2, '0')}E${(ep.episodeNumber ?? 1).toString().padLeft(2, '0')} · ${ep.title ?? ep.fileName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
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
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaTag extends StatelessWidget {
  const _MetaTag({required this.label, this.highlight = false});

  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: highlight
            ? AppTheme.accent.withValues(alpha: 0.18)
            : AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: highlight ? AppTheme.accent : AppTheme.border,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: highlight ? AppTheme.accent : AppTheme.textSecondary,
        ),
      ),
    );
  }
}
