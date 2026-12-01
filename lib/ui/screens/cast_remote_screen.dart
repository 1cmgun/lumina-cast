import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../models/cast_device.dart';
import '../../services/cast/cast_manager.dart';

class CastRemoteScreen extends ConsumerWidget {
  const CastRemoteScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(castManagerProvider);
    final manager = ref.read(castManagerProvider.notifier);

    final isPlaying = state.status == CastStatus.playing;
    final maxMs = state.duration.inMilliseconds > 0
        ? state.duration.inMilliseconds.toDouble()
        : 1.0;
    final curMs = state.position.inMilliseconds
        .clamp(0, maxMs.toInt())
        .toDouble();

    return Scaffold(
      appBar: AppBar(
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
              const SizedBox(height: 24),
              Slider(
                value: curMs,
                max: maxMs,
                activeColor: AppTheme.accent,
                onChanged: (v) {
                  manager.seekTo(Duration(milliseconds: v.toInt()));
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _fmt(state.position),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    Text(
                      _fmt(state.duration),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    iconSize: 34,
                    icon: const Icon(Icons.replay_10_rounded),
                    onPressed: () {
                      final target =
                          state.position - const Duration(seconds: 15);
                      manager.seekTo(
                        target < Duration.zero ? Duration.zero : target,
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
                      manager.seekTo(
                        state.position + const Duration(seconds: 30),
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
