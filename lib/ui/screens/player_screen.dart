import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../app/theme.dart';
import '../../models/media_item.dart';
import '../../providers/library_provider.dart';
import '../../services/proxy/local_media_proxy_server.dart';
import '../../services/storage/database_service.dart';
import '../widgets/cast_device_sheet.dart';

class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({super.key, required this.item});

  final MediaItem item;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  late final Player _player;
  late final VideoController _controller;

  bool _initializing = true;
  String? _error;
  bool _showOverlay = true;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _playing = false;
  Timer? _saveTimer;
  RegisteredCastMedia? _registered;

  @override
  void initState() {
    super.initState();
    _player = Player();
    _controller = VideoController(_player);
    WakelockPlus.enable();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
      DeviceOrientation.portraitUp,
    ]);
    _initPlayback();
  }

  Future<void> _initPlayback() async {
    try {
      final db = ref.read(databaseServiceProvider);
      final source = await db.getWebDavSourceById(widget.item.sourceId);
      if (source == null) {
        throw StateError('找不到关联的 WebDAV 数据源');
      }
      final password = await db.getSourcePassword(source.id);
      final proxy = ref.read(localProxyProvider);

      final registered = await proxy.registerMedia(
        source: source,
        password: password,
        media: widget.item,
      );
      _registered = registered;

      _player.stream.position.listen((pos) {
        if (mounted) setState(() => _position = pos);
      });
      _player.stream.duration.listen((dur) {
        if (mounted) setState(() => _duration = dur);
      });
      _player.stream.playing.listen((isPlaying) {
        if (mounted) setState(() => _playing = isPlaying);
      });

      await _player.open(Media(registered.streamUrl));

      if (registered.subtitleUrls.isNotEmpty) {
        await _player.setSubtitleTrack(
          SubtitleTrack.uri(
            registered.subtitleUrls.first,
            title: widget.item.subtitles.first.name,
            language: widget.item.subtitles.first.language,
          ),
        );
      }

      if (widget.item.positionMs > 5000) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await _player.seek(Duration(milliseconds: widget.item.positionMs));
      }

      _saveTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => _persistProgress(),
      );

      if (mounted) {
        setState(() => _initializing = false);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _initializing = false;
        });
      }
    }
  }

  Future<void> _persistProgress() async {
    if (_duration <= Duration.zero) return;
    await ref.read(databaseServiceProvider).updateWatchProgress(
          mediaId: widget.item.id,
          positionMs: _position.inMilliseconds,
          durationMs: _duration.inMilliseconds,
        );
  }

  Future<void> _handoffToCast() async {
    final currentPos = _position;
    await _player.pause();
    await _persistProgress();
    if (!mounted) return;
    await showCastDeviceSheet(
      context,
      item: widget.item,
      startFrom: currentPos,
    );
  }

  Future<void> _showSubtitlePicker() async {
    final subs = widget.item.subtitles;
    final subUrls = _registered?.subtitleUrls ?? [];
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text(
                '选择外挂字幕',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.subtitles_off_outlined),
              title: const Text('关闭字幕'),
              onTap: () {
                _player.setSubtitleTrack(SubtitleTrack.no());
                Navigator.pop(ctx);
              },
            ),
            for (var i = 0; i < subs.length; i++)
              ListTile(
                leading: const Icon(Icons.subtitles_outlined),
                title: Text(subs[i].name),
                subtitle: Text(subs[i].language.toUpperCase()),
                onTap: () {
                  if (i < subUrls.length) {
                    _player.setSubtitleTrack(
                      SubtitleTrack.uri(
                        subUrls[i],
                        title: subs[i].name,
                        language: subs[i].language,
                      ),
                    );
                  }
                  Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _persistProgress();
    ref.invalidate(mediaItemsProvider);
    _player.dispose();
    WakelockPlus.disable();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
    ]);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onTap: () => setState(() => _showOverlay = !_showOverlay),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: Video(
                controller: _controller,
                controls: NoVideoControls,
              ),
            ),
            if (_initializing)
              const Center(child: CircularProgressIndicator()),
            if (_error != null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    '播放失败: $_error',
                    style: const TextStyle(color: Colors.redAccent),
                  ),
                ),
              ),
            if (_showOverlay) ...[
              Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black87,
                      Colors.transparent,
                      Colors.transparent,
                      Colors.black87,
                    ],
                  ),
                ),
              ),
              SafeArea(
                child: Column(
                  children: [
                    Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back_ios_new),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                        Expanded(
                          child: Text(
                            widget.item.displayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (widget.item.subtitles.isNotEmpty)
                          IconButton(
                            icon: const Icon(Icons.subtitles_outlined),
                            tooltip: '字幕',
                            onPressed: _showSubtitlePicker,
                          ),
                        IconButton(
                          icon: const Icon(
                            Icons.cast_rounded,
                            color: AppTheme.accent,
                          ),
                          tooltip: '投屏接力',
                          onPressed: _handoffToCast,
                        ),
                      ],
                    ),
                    const Spacer(),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          iconSize: 36,
                          icon: const Icon(Icons.replay_10_rounded),
                          onPressed: () {
                            final next = _position - const Duration(seconds: 10);
                            _player.seek(
                              next < Duration.zero ? Duration.zero : next,
                            );
                          },
                        ),
                        const SizedBox(width: 24),
                        IconButton(
                          iconSize: 56,
                          icon: Icon(
                            _playing
                                ? Icons.pause_circle_filled_rounded
                                : Icons.play_circle_filled_rounded,
                            color: AppTheme.accent,
                          ),
                          onPressed: _player.playOrPause,
                        ),
                        const SizedBox(width: 24),
                        IconButton(
                          iconSize: 36,
                          icon: const Icon(Icons.forward_30_rounded),
                          onPressed: () {
                            final next = _position + const Duration(seconds: 30);
                            _player.seek(next);
                          },
                        ),
                      ],
                    ),
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Row(
                        children: [
                          Text(
                            _formatDuration(_position),
                            style: const TextStyle(fontSize: 12),
                          ),
                          Expanded(
                            child: Slider(
                              value: _duration.inMilliseconds > 0
                                  ? _position.inMilliseconds
                                      .clamp(0, _duration.inMilliseconds)
                                      .toDouble()
                                  : 0,
                              max: _duration.inMilliseconds > 0
                                  ? _duration.inMilliseconds.toDouble()
                                  : 1,
                              activeColor: AppTheme.accent,
                              onChanged: (v) {
                                _player.seek(Duration(milliseconds: v.toInt()));
                              },
                            ),
                          ),
                          Text(
                            _formatDuration(_duration),
                            style: const TextStyle(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _formatDuration(Duration d) {
    final h = d.inHours;
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
