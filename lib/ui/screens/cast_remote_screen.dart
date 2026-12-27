import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../models/cast_device.dart';
import '../../services/cast/cast_manager.dart';

class CastRemoteScreen extends ConsumerStatefulWidget {
  const CastRemoteScreen({super.key});

  @override
  ConsumerState<CastRemoteScreen> createState() => _CastRemoteScreenState();
}

class _CastRemoteScreenState extends ConsumerState<CastRemoteScreen> {
  /// 拖动中的临时进度（毫秒）。为 null 表示没在拖。
  /// 拖动时只更新这个值，松手才向电视下发一次 seek，
  /// 避免手指移动过程中连续发请求、以及被轮询回写导致滑块回弹。
  double? _dragMs;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(castManagerProvider);
    final manager = ref.read(castManagerProvider.notifier);

    final isPlaying = state.status == CastStatus.playing;
    final totalMs = state.duration.inMilliseconds;
    final canSeek = totalMs > 0;
    final maxMs = canSeek ? totalMs.toDouble() : 1.0;
    final liveMs = state.position.inMilliseconds
        .clamp(0, maxMs.toInt())
        .toDouble();
    final shownMs = (_dragMs ?? liveMs).clamp(0.0, maxMs).toDouble();
    final isDragging = _dragMs != null;
    final shownPosition = Duration(milliseconds: shownMs.toInt());

    Future<void> commitSeek(double valueMs) async {
      setState(() => _dragMs = valueMs);
      await manager.seekTo(Duration(milliseconds: valueMs.toInt()));
      if (mounted) setState(() => _dragMs = null);
    }

    return Scaffold(
      appBar: AppBar(
        // Back must return to where the remote was opened from, not unwind
        // the root navigator (which can drop the app).
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, size: 18),
          tooltip: '返回',
          onPressed: () {
            final router = GoRouter.maybeOf(context);
            if (router != null && router.canPop()) {
              router.pop();
            } else if (Navigator.of(context).canPop()) {
              Navigator.of(context).pop();
            }
          },
        ),
        title: Text(state.activeDevice?.name ?? '投屏遥控器'),
        actions: [
          if (state.activeDevice != null)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Chip(
                label: Text(
                  state.activeDevice!.protocolLabel,
                  style: const TextStyle(fontSize: 11, color: AppTheme.accent),
                ),
                backgroundColor: AppTheme.accent.withValues(alpha: 0.14),
                side: BorderSide.none,
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: state.posterUrl != null
                        ? CachedNetworkImage(
                            imageUrl: state.posterUrl!,
                            height: 280,
                            fit: BoxFit.cover,
                          )
                        : Container(
                            width: 210,
                            height: 280,
                            color: AppTheme.surfaceElevated,
                            child: const Icon(
                              Icons.cast_connected_rounded,
                              size: 64,
                              color: AppTheme.accent,
                            ),
                          ),
                  ),
                ),
              ),
              Text(
                state.mediaTitle ?? '未在播放',
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _statusLabel(state),
                style: TextStyle(
                  fontSize: 13,
                  color: state.status == CastStatus.error
                      ? Colors.redAccent
                      : AppTheme.textSecondary,
                ),
              ),
              if (state.status != CastStatus.error &&
                  state.errorMessage != null) ...[
                const SizedBox(height: 4),
                Text(
                  state.errorMessage!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.redAccent,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: isDragging ? 6 : 4,
                  thumbShape: RoundSliderThumbShape(
                    enabledThumbRadius: isDragging ? 9 : 7,
                  ),
                ),
                child: Slider(
                  value: shownMs,
                  max: maxMs,
                  activeColor: AppTheme.accent,
                  onChanged: canSeek
                      ? (v) => setState(() => _dragMs = v)
                      : null,
                  onChangeEnd: canSeek ? (v) => commitSeek(v) : null,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _fmt(shownPosition),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            isDragging ? FontWeight.w600 : FontWeight.w400,
                        color: isDragging
                            ? AppTheme.accent
                            : AppTheme.textSecondary,
                      ),
                    ),
                    Text(
                      canSeek ? _fmt(state.duration) : '--:--',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (!canSeek)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    '电视端尚未上报影片时长，可先用下方 ±30 秒按钮调整',
                    style: TextStyle(
                      fontSize: 11,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    iconSize: 34,
                    icon: const Icon(Icons.replay_10_rounded),
                    onPressed: () {
                      final target = shownPosition - const Duration(seconds: 15);
                      commitSeek(
                        (target < Duration.zero
                                ? Duration.zero
                                : target)
                            .inMilliseconds
                            .toDouble(),
                      );
                    },
                  ),
                  const SizedBox(width: 24),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      shape: const CircleBorder(),
                      padding: const EdgeInsets.all(18),
                    ),
                    onPressed: manager.togglePlayPause,
                    child: Icon(
                      isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 36,
                    ),
                  ),
                  const SizedBox(width: 24),
                  IconButton(
                    iconSize: 34,
                    icon: const Icon(Icons.forward_30_rounded),
                    onPressed: () {
                      final target = shownPosition + const Duration(seconds: 30);
                      commitSeek(
                        (canSeek && target > state.duration
                                ? state.duration
                                : target)
                            .inMilliseconds
                            .toDouble(),
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 20),
              if (state.activeDevice?.protocol != CastProtocol.airplay)
                Row(
                  children: [
                    const Icon(
                      Icons.volume_down_rounded,
                      color: AppTheme.textSecondary,
                    ),
                    Expanded(
                      child: Slider(
                        value: state.volume.toDouble(),
                        min: 0,
                        max: 100,
                        divisions: 20,
                        activeColor: AppTheme.accentSecondary,
                        onChanged: (v) => manager.setVolume(v.toInt()),
                      ),
                    ),
                    const Icon(
                      Icons.volume_up_rounded,
                      color: AppTheme.textSecondary,
                    ),
                  ],
                ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                    side: const BorderSide(color: Colors.redAccent),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: () async {
                    await manager.stopCasting();
                    if (context.mounted) {
                      Navigator.of(context).pop();
                    }
                  },
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('结束投屏并保存进度'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _statusLabel(CastSessionState state) {
    if (state.status == CastStatus.error) {
      return state.errorMessage ?? '投屏失败';
    }
    return switch (state.status) {
      CastStatus.connecting => '正在建立局域网连接...',
      CastStatus.buffering => '电视缓冲中...',
      CastStatus.playing => '正在电视端播放',
      CastStatus.paused => '已暂停',
      CastStatus.stopped => '已停止',
      _ => '准备就绪',
    };
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
