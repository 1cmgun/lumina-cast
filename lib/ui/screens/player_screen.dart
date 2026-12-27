import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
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

  /// All tracks the container exposes (audio / subtitle / video).
  Tracks _tracks = const Tracks();

  /// Currently selected tracks reported by the player.
  Track _selected = const Track();
  StreamSubscription<Tracks>? _tracksSub;
  StreamSubscription<Track>? _selectedSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<bool>? _playingSub;

  /// Set as soon as the user leaves or the page is torn down. Every step of
  /// [_initPlayback] checks it so a slow WebDAV handshake cannot resurrect the
  /// player after the page is gone.
  bool _disposed = false;

  /// True while a leave request (back button / gesture) is being handled, so
  /// holding the key never starts two teardowns in parallel.
  bool _leaving = false;

  /// Whether this page currently owns a back handler (PopScope enabled).
  /// Controlled explicitly instead of relying on go_router internals.
  bool _popEnabled = false;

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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Register the back handler only while this page is the top-most route.
    // A PopScope that stays `canPop:false` after this page is covered (for
    // example by the system keyboard, which Flutter also reports as a pop)
    // would swallow every later back gesture and trap the user forever.
    //
    // ModalRoute.isCurrentOf is an inherited value: it marks this widget
    // dirty whenever another route is pushed on top of or removed from the
    // player, so the PopScope below is rebuilt at the right time.
    final onTop = ModalRoute.isCurrentOf(context) ?? true;
    if (onTop != _popEnabled) {
      // didChangeDependencies runs right before build, so the rebuild is
      // guaranteed to pick up the new value.
      _popEnabled = onTop;
    }
  }

  Future<void> _initPlayback() async {
    try {
      final db = ref.read(databaseServiceProvider);
      final source = await db.getWebDavSourceById(widget.item.sourceId);
      if (_disposed || !mounted) return;
      if (source == null) {
        throw StateError('找不到关联的 WebDAV 数据源');
      }
      final password = await db.getSourcePassword(source.id);
      if (_disposed || !mounted) return;
      final proxy = ref.read(localProxyProvider);

      final registered = await proxy.registerMedia(
        source: source,
        password: password,
        media: widget.item,
      );
      // The page may have been closed while registerMedia was still running;
      // release the session instead of letting it leak a half-open upstream.
      if (_disposed || !mounted) {
        proxy.unregisterSession(registered.token);
        return;
      }
      _registered = registered;

      _positionSub = _player.stream.position.listen((pos) {
        if (mounted) setState(() => _position = pos);
      });
      _durationSub = _player.stream.duration.listen((dur) {
        if (mounted) setState(() => _duration = dur);
      });
      _playingSub = _player.stream.playing.listen((isPlaying) {
        if (mounted) setState(() => _playing = isPlaying);
      });

      // Track lists arrive after the container is parsed, so subscribe before
      // opening the media to avoid missing the first emission.
      _tracksSub = _player.stream.tracks.listen((tracks) {
        if (mounted) setState(() => _tracks = tracks);
      });
      _selectedSub = _player.stream.track.listen((track) {
        if (mounted) setState(() => _selected = track);
      });

      await _player.open(Media(registered.streamUrl));
      if (_disposed) return;

      if (registered.subtitleUrls.isNotEmpty &&
          widget.item.subtitles.isNotEmpty) {
        await _player.setSubtitleTrack(
          SubtitleTrack.uri(
            registered.subtitleUrls.first,
            title: widget.item.subtitles.first.name,
            language: widget.item.subtitles.first.language,
          ),
        );
      }

      if (widget.item.positionMs > 5000 && !_disposed) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (_disposed) return;
        await _player.seek(Duration(milliseconds: widget.item.positionMs));
      }

      if (_disposed) return;
      _saveTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => _persistProgress(),
      );

      if (mounted) {
        setState(() => _initializing = false);
      }
    } catch (e) {
      if (!_disposed && mounted) {
        setState(() {
          _error = e.toString();
          _initializing = false;
        });
      }
    }
  }

  Future<void> _persistProgress() async {
    if (_disposed) return;
    if (_duration <= Duration.zero) return;
    try {
      await ref.read(databaseServiceProvider).updateWatchProgress(
            mediaId: widget.item.id,
            positionMs: _position.inMilliseconds,
            durationMs: _duration.inMilliseconds,
          );
    } catch (_) {
      // Losing a progress write must never block leaving the player.
    }
  }

  /// Single teardown path for the player widget.
  ///
  /// `ref` is only safe to touch while the widget is still mounted, so callers
  /// that run before `dispose` (back button, back gesture) reach this first and
  /// `dispose` simply runs it again. Everything here is idempotent: media_kit
  /// tolerates stop/dispose being called twice, and canceling the same
  /// subscriptions twice is a no-op — far better than a half-stopped player
  /// that keeps decoding audio.
  Future<void> _shutdownPlayback({bool releaseRef = true}) async {
    if (_disposed) return;
    _disposed = true;

    _saveTimer?.cancel();
    _saveTimer = null;

    await _tracksSub?.cancel();
    await _selectedSub?.cancel();
    await _positionSub?.cancel();
    await _durationSub?.cancel();
    await _playingSub?.cancel();
    _tracksSub = null;
    _selectedSub = null;
    _positionSub = null;
    _durationSub = null;
    _playingSub = null;

    if (releaseRef) {
      // Persist the final position while the ProviderScope is still alive.
      await _persistProgress();
      try {
        ref.invalidate(mediaItemsProvider);
      } catch (_) {}
    }

    // Proxy session only exists once registerMedia finished; release the
    // upstream connection so it cannot keep feeding the old player.
    final token = _registered?.token;
    if (token != null && releaseRef) {
      try {
        ref.read(localProxyProvider).unregisterSession(token);
      } catch (_) {}
    }

    try {
      await _player.stop();
    } catch (_) {}
    try {
      await _player.dispose();
    } catch (_) {}
  }

  /// Leaves the player page: stop playback, release the proxy session, then pop
  /// exactly one route.
  ///
  /// Deliberately guarded by [_leaving] so a double tap on the back button (or
  /// a back press racing with the AppBar button) cannot pop twice — popping
  /// twice is what used to send the app straight back to the home screen.
  Future<void> _handleBack() async {
    if (_leaving) return;
    // If the page is covered (a sheet is open, the keyboard is up, a dialog is
    // shown), the back gesture belongs to that overlay, not to the player.
    // Tearing the player down here is what made "back" feel like it quit.
    if (!_popEnabled) {
      // Whatever sits on top (system keyboard, bottom sheet) owns this back
      // event; PopScope itself is already open in that state so the
      // framework pops it without reaching us.
      return;
    }
    _leaving = true;
    try {
      await _shutdownPlayback();
      if (!mounted) return;
      // Leave through go_router's own stack. `Navigator.pop()` on a GoRouter
      // page was fragile: depending on how the page was reached it could
      // either drop the whole shell or pop nothing and leave the user staring
      // at a dead player. `router.pop()` knows the real history.
      final router = GoRouter.maybeOf(context);
      if (router != null && router.canPop()) {
        router.pop();
      } else {
        final navigator = Navigator.of(context);
        if (navigator.canPop()) navigator.pop();
      }
    } finally {
      _leaving = false;
    }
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
    // The device sheet itself never starts local playback again, but a
    // rendered frame or a pending seek may have left the decoder running.
    if (!_disposed && mounted && _playing) {
      _player.pause();
    }
  }

  Future<void> _showSubtitlePicker() async {
    final externalSubs = widget.item.subtitles;
    final subUrls = _registered?.subtitleUrls ?? const <String>[];
    final embedded = _tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no' && !t.uri)
        .toList();

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const _SheetHeader('字幕'),
            ListTile(
              leading: const Icon(Icons.subtitles_off_outlined),
              title: const Text('关闭字幕'),
              selected: _selected.subtitle.id == 'no',
              onTap: () {
                _player.setSubtitleTrack(SubtitleTrack.no());
                Navigator.pop(ctx);
              },
            ),
            if (embedded.isNotEmpty) ...[
              const _SheetSectionLabel('内封字幕'),
              for (var i = 0; i < embedded.length; i++)
                ListTile(
                  leading: const Icon(Icons.closed_caption_outlined),
                  title: Text(
                    _trackLabel(
                      embedded[i].title,
                      embedded[i].language,
                      embedded[i].codec,
                      null,
                      i,
                      '内封字幕',
                    ),
                  ),
                  trailing: embedded[i].isDefault == true
                      ? const Text('默认', style: TextStyle(fontSize: 11))
                      : null,
                  selected: _selected.subtitle.id == embedded[i].id,
                  onTap: () {
                    _player.setSubtitleTrack(embedded[i]);
                    Navigator.pop(ctx);
                  },
                ),
            ],
            if (externalSubs.isNotEmpty) ...[
              const _SheetSectionLabel('外挂字幕'),
              for (var i = 0; i < externalSubs.length; i++)
                ListTile(
                  leading: const Icon(Icons.subtitles_outlined),
                  title: Text(externalSubs[i].name),
                  subtitle: Text(externalSubs[i].language.toUpperCase()),
                  onTap: () {
                    if (i < subUrls.length) {
                      _player.setSubtitleTrack(
                        SubtitleTrack.uri(
                          subUrls[i],
                          title: externalSubs[i].name,
                          language: externalSubs[i].language,
                        ),
                      );
                    }
                    Navigator.pop(ctx);
                  },
                ),
            ],
            if (embedded.isEmpty && externalSubs.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 4, 20, 20),
                child: Text(
                  '这个文件没有内封字幕，也没有找到同名外挂字幕。',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showAudioPicker() async {
    final audioTracks = _tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const _SheetHeader('音轨'),
            ListTile(
              leading: const Icon(Icons.hd_outlined),
              title: const Text('自动（跟随文件默认）'),
              selected: _selected.audio.id == 'auto',
              onTap: () {
                _player.setAudioTrack(AudioTrack.auto());
                Navigator.pop(ctx);
              },
            ),
            for (var i = 0; i < audioTracks.length; i++)
              ListTile(
                leading: const Icon(Icons.audiotrack_outlined),
                title: Text(
                  _trackLabel(
                    audioTracks[i].title,
                    audioTracks[i].language,
                    audioTracks[i].codec,
                    audioTracks[i].channelscount,
                    i,
                    '音轨',
                  ),
                ),
                trailing: audioTracks[i].isDefault == true
                    ? const Text('默认', style: TextStyle(fontSize: 11))
                    : null,
                selected: _selected.audio.id == audioTracks[i].id,
                onTap: () {
                  _player.setAudioTrack(audioTracks[i]);
                  Navigator.pop(ctx);
                },
              ),
            ListTile(
              leading: const Icon(Icons.volume_off_outlined),
              title: const Text('关闭音轨'),
              selected: _selected.audio.id == 'no',
              onTap: () {
                _player.setAudioTrack(AudioTrack.no());
                Navigator.pop(ctx);
              },
            ),
          ],
        ),
      ),
    );
  }

  String _trackLabel(
    String? title,
    String? language,
    String? codec,
    int? channels,
    int index,
    String fallback,
  ) {
    final parts = <String>[];
    final t = title?.trim();
    final l = language?.trim();
    final c = codec?.trim();
    if (t != null && t.isNotEmpty) parts.add(t);
    if (l != null && l.isNotEmpty && l != 'und') parts.add(l.toUpperCase());
    if (c != null && c.isNotEmpty) parts.add(c.toUpperCase());
    if (channels != null && channels > 0) parts.add('$channels 声道');
    if (parts.isEmpty) parts.add('$fallback ${index + 1}');
    return parts.join(' · ');
  }

  @override
  void dispose() {
    // The normal path is _handleBack -> _shutdownPlayback, which already ran
    // and marked _disposed. If the page is removed some other way (system
    // back, route replacement), shut the player down here and do not touch
    // `ref` (Riverpod forbids it once the widget is being disposed).
    _shutdownPlayback(releaseRef: false);
    WakelockPlus.disable();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
    ]);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Handle Android back / iOS swipe-back ourselves: stop the player and
      // pop exactly one route. Letting the framework pop first leaves the
      // native player running for a moment, which is the "sound keeps playing
      // after I left" symptom.
      //
      // `_popEnabled` is true only while this page is the top-most route: an
      // always-on PopScope(canPop:false) also intercepts the keyboard's own
      // "back to hide keyboard" event, so once the player sat underneath a
      // system overlay nothing could pop it anymore.
      canPop: !_popEnabled,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          // Always goes through _handleBack: it re-checks that this page is
          // the top route, so an event that arrives before the rebuild (the
          // keyboard closing, a sheet dismissing) simply falls through to the
          // framework's own pop instead of tearing the player down.
          _handleBack();
        }
      },
      child: Scaffold(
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
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          '播放失败: $_error',
                          style: const TextStyle(color: Colors.redAccent),
                        ),
                      ),
                      TextButton(
                        onPressed: _handleBack,
                        child: const Text('返回'),
                      ),
                    ],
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
                            onPressed: _handleBack,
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
                          if (_tracks.audio.length > 2)
                            IconButton(
                              icon: const Icon(Icons.audiotrack_outlined),
                              tooltip: '音轨',
                              onPressed: _showAudioPicker,
                            ),
                          if (_tracks.subtitle.length > 2 ||
                              widget.item.subtitles.isNotEmpty)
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
                              final next =
                                  _position - const Duration(seconds: 10);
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
                              final next =
                                  _position + const Duration(seconds: 30);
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
                                  _player.seek(
                                    Duration(milliseconds: v.toInt()),
                                  );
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

class _SheetHeader extends StatelessWidget {
  const _SheetHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _SheetSectionLabel extends StatelessWidget {
  const _SheetSectionLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: AppTheme.textSecondary,
        ),
      ),
    );
  }
}
