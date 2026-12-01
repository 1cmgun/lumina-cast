import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../models/cast_device.dart';
import '../../services/cast/cast_manager.dart';

class MiniCastBar extends ConsumerWidget {
  const MiniCastBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final castState = ref.watch(castManagerProvider);
    if (!castState.isActive) return const SizedBox.shrink();

    final isPlaying = castState.status == CastStatus.playing;

    return GestureDetector(
      onTap: () => context.push('/cast-remote'),
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppTheme.surfaceElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppTheme.accent.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: castState.posterUrl != null
                  ? CachedNetworkImage(
                      imageUrl: castState.posterUrl!,
                      width: 34,
                      height: 46,
                      fit: BoxFit.cover,
                    )
                  : Container(
                      width: 34,
                      height: 46,
                      color: AppTheme.surface,
                      child: const Icon(
                        Icons.cast_connected,
                        size: 18,
                        color: AppTheme.accent,
                      ),
                    ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    castState.mediaTitle ?? '正在投屏',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '已连接 ${castState.activeDevice?.name ?? ""}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppTheme.accent,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: Icon(
                isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: AppTheme.textPrimary,
              ),
              onPressed: () =>
                  ref.read(castManagerProvider.notifier).togglePlayPause(),
            ),
            IconButton(
              icon: const Icon(Icons.close_rounded, color: AppTheme.textSecondary),
              onPressed: () =>
                  ref.read(castManagerProvider.notifier).stopCasting(),
            ),
          ],
        ),
      ),
    );
  }
}
