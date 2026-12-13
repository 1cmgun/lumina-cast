import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/cast_device.dart';
import '../../models/media_item.dart';
import '../proxy/local_media_proxy_server.dart';
import '../storage/database_service.dart';
import 'airplay_bridge.dart';
import 'chromecast_bridge.dart';
import 'dlna_service.dart';

final castManagerProvider =
    NotifierProvider<CastManager, CastSessionState>(CastManager.new);

final discoveredDevicesProvider =
    StateProvider<List<CastDevice>>((ref) => const []);

final castDiagnosticsProvider =
    StateProvider<DlnaDiscoveryReport?>((ref) => null);

class CastManager extends Notifier<CastSessionState> {
  static const MethodChannel _lifecycleChannel =
      MethodChannel('com.luminacast/lifecycle');

  final SsdpDiscoveryService _ssdp = SsdpDiscoveryService();
  final DlnaSoapClient _dlna = DlnaSoapClient();
  final AirPlayBridge _airplay = AirPlayBridge();
  final ChromecastBridge _chromecast = ChromecastBridge();

  Timer? _pollTimer;
  StreamSubscription<Map<dynamic, dynamic>>? _nativeEventSub;

  /// 正在向电视下发 seek 时为 true，期间暂停进度轮询回写，
  /// 否则渲染器返回的旧位置会让手机端进度条瞬间回弹。
  bool _isSeeking = false;
  int _seekSeq = 0;

  @override
  CastSessionState build() {
    ref.onDispose(() {
      _pollTimer?.cancel();
      _nativeEventSub?.cancel();
    });
    return const CastSessionState();
  }

  Future<List<CastDevice>> scanAllDevices() async {
    final results = <CastDevice>[];
    await _acquireDiscoveryMulticastLock();

    try {
      final dlnaFuture = _ssdp.discoverWithReport();
      final castFuture = _chromecast.discoverDevices();

      final dlnaReport = await dlnaFuture;
      final castDevices = await castFuture;

      ref.read(castDiagnosticsProvider.notifier).state = dlnaReport;

      results.addAll(dlnaReport.devices);
      results.addAll(castDevices);

      if (_airplay.isSupported) {
        results.add(
          const CastDevice(
            id: 'ios_airplay_system_picker',
            name: 'AirPlay / 隔空播放',
            protocol: CastProtocol.airplay,
            modelName: 'Apple TV / 支持隔空播放的电视',
          ),
        );
      }

      ref.read(discoveredDevicesProvider.notifier).state = results;
      return results;
    } finally {
      await _releaseDiscoveryMulticastLock();
    }
  }

  Future<CastDevice?> addManualDlnaDevice(String locationUrl) async {
    final dev = await _ssdp.probeLocationUrl(locationUrl);
    if (dev == null) return null;

    final current = ref.read(discoveredDevicesProvider);
    final updated = [
      ...current.where((d) => d.id != dev.id),
      dev,
    ];
    ref.read(discoveredDevicesProvider.notifier).state = updated;
    return dev;
  }

  Future<void> startCasting({
    required CastDevice device,
    required MediaItem item,
    Duration? startFrom,
    CastStreamMode streamMode = CastStreamMode.auto,
  }) async {
    final db = ref.read(databaseServiceProvider);
    final proxy = ref.read(localProxyProvider);

    state = state.copyWith(
      activeDevice: device,
      mediaTitle: item.displayTitle,
      posterUrl: item.posterUrl,
      mediaId: item.id,
      status: CastStatus.connecting,
      streamMode: streamMode,
      clearError: true,
    );

    try {
      final source = await db.getWebDavSourceById(item.sourceId);
      if (source == null) {
        throw StateError('找不到关联的 WebDAV 数据源');
      }
      final password = await db.getSourcePassword(source.id);
      final registered = await proxy.registerMedia(
        source: source,
        password: password,
        media: item,
      );

      final targetUrl = proxy.chooseBestStreamUrl(registered, item, streamMode);
      final subtitleUrl = registered.subtitleUrls.isNotEmpty
          ? registered.subtitleUrls.first
          : null;
      final resumePos = startFrom ?? Duration(milliseconds: item.positionMs);

      await _startBackgroundKeepAlive(item.displayTitle);

      switch (device.protocol) {
        case CastProtocol.dlna:
          final controlUrl = device.avTransportControlUrl!;
          await _dlna.setAVTransportURI(
            controlUrl: controlUrl,
            mediaUrl: targetUrl,
            title: item.displayTitle,
            mimeType: registered.mimeType,
            subtitleUrl: subtitleUrl,
          );
          await _dlna.play(controlUrl);
          if (resumePos > const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 600));
            try {
              await _dlna.seek(controlUrl, resumePos);
            } catch (_) {}
          }
          _startDlnaPolling(device, item.id);
          break;

        case CastProtocol.airplay:
          await _airplay.showRoutePickerAndPlay(
            url: targetUrl,
            title: item.displayTitle,
            startPositionMs: resumePos.inMilliseconds,
          );
          _listenNativeEvents(_airplay.events, item.id);
          break;

        case CastProtocol.chromecast:
          await _chromecast.loadMedia(
            deviceId: device.id,
            url: targetUrl,
            title: item.displayTitle,
            mimeType: registered.mimeType,
            posterUrl: item.posterUrl,
            subtitleUrl: subtitleUrl,
            startPositionMs: resumePos.inMilliseconds,
          );
          _listenNativeEvents(_chromecast.events, item.id);
          break;
      }

      state = state.copyWith(
        status: CastStatus.playing,
        activeStreamUrl: targetUrl,
        position: resumePos,
        // 先用本地已知时长填充，电视端 GetPositionInfo 返回时长前也能拖动进度条。
        duration: item.durationMs > 0
            ? Duration(milliseconds: item.durationMs)
            : state.duration,
      );
    } catch (e) {
      state = state.copyWith(
        status: CastStatus.error,
        errorMessage: e.toString(),
      );
    }
  }

  Future<void> togglePlayPause() async {
    final device = state.activeDevice;
    if (device == null) return;
    final isPlaying = state.status == CastStatus.playing;

    switch (device.protocol) {
      case CastProtocol.dlna:
        final url = device.avTransportControlUrl!;
        if (isPlaying) {
          await _dlna.pause(url);
          state = state.copyWith(status: CastStatus.paused);
        } else {
          await _dlna.play(url);
          state = state.copyWith(status: CastStatus.playing);
        }
        break;
      case CastProtocol.airplay:
        if (isPlaying) {
          await _airplay.pause();
          state = state.copyWith(status: CastStatus.paused);
        } else {
          await _airplay.play();
          state = state.copyWith(status: CastStatus.playing);
        }
        break;
      case CastProtocol.chromecast:
        if (isPlaying) {
          await _chromecast.pause();
          state = state.copyWith(status: CastStatus.paused);
        } else {
          await _chromecast.play();
          state = state.copyWith(status: CastStatus.playing);
        }
        break;
    }
  }

  /// 把播放进度同步到电视端。仅在用户松手时调用一次，拖动过程中不要调用。
  Future<void> seekTo(Duration position) async {
    final device = state.activeDevice;
    if (device == null) return;

    final total = state.duration;
    var target = position < Duration.zero ? Duration.zero : position;
    if (total > Duration.zero && target > total) target = total;

    // 先本地落位，让滑块立刻跟手，不必等电视回包。
    state = state.copyWith(position: target, clearError: true);

    final seq = ++_seekSeq;
    _isSeeking = true;
    final wasPlaying = state.status == CastStatus.playing;
    try {
      switch (device.protocol) {
        case CastProtocol.dlna:
          final controlUrl = device.avTransportControlUrl;
          if (controlUrl == null) {
            throw StateError('该设备未提供播放控制地址');
          }
          await _dlna.seek(controlUrl, target);
          if (wasPlaying) _resumeIfPaused(controlUrl);
          break;
        case CastProtocol.airplay:
          await _airplay.seek(target);
          break;
        case CastProtocol.chromecast:
          await _chromecast.seek(target);
          break;
      }
    } catch (e) {
      state = state.copyWith(errorMessage: '调整进度失败：$e');
    } finally {
      // 多数电视在 seek 后仍会短暂上报旧位置，延后解除保护再让轮询接管。
      Future<void>.delayed(const Duration(milliseconds: 900), () {
        if (_seekSeq == seq) _isSeeking = false;
      });
    }
  }

  /// 部分电视/投屏器收到 seek 后会停在暂停状态，这里兜底恢复播放。
  void _resumeIfPaused(String controlUrl) {
    Future<void>.delayed(const Duration(milliseconds: 700), () async {
      try {
        final transport = await _dlna.getTransportState(controlUrl);
        if (transport == 'PAUSED_PLAYBACK') {
          await _dlna.play(controlUrl);
          state = state.copyWith(status: CastStatus.playing);
        }
      } catch (_) {}
    });
  }

  Future<void> setVolume(int volume) async {
    final device = state.activeDevice;
    if (device == null) return;
    final clamped = volume.clamp(0, 100);
    state = state.copyWith(volume: clamped);

    switch (device.protocol) {
      case CastProtocol.dlna:
        final renderingUrl = device.renderingControlUrl;
        if (renderingUrl != null) {
          await _dlna.setVolume(renderingUrl, clamped);
        }
        break;
      case CastProtocol.airplay:
        break;
      case CastProtocol.chromecast:
        await _chromecast.setVolume(clamped);
        break;
    }
  }

  Future<void> stopCasting() async {
    final device = state.activeDevice;
    final mediaId = state.mediaId;
    final pos = state.position;
    final dur = state.duration;

    _pollTimer?.cancel();
    _nativeEventSub?.cancel();

    if (mediaId != null && dur > Duration.zero) {
      await ref.read(databaseServiceProvider).updateWatchProgress(
            mediaId: mediaId,
            positionMs: pos.inMilliseconds,
            durationMs: dur.inMilliseconds,
          );
    }

    if (device != null) {
      try {
        switch (device.protocol) {
          case CastProtocol.dlna:
            await _dlna.stop(device.avTransportControlUrl!);
            break;
          case CastProtocol.airplay:
            await _airplay.stop();
            break;
          case CastProtocol.chromecast:
            await _chromecast.stop();
            break;
        }
      } catch (_) {}
    }

    await _stopBackgroundKeepAlive();
    state = const CastSessionState();
  }

  void _startDlnaPolling(CastDevice device, String mediaId) {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (state.activeDevice?.id != device.id) return;
      if (_isSeeking) return;
      try {
        final controlUrl = device.avTransportControlUrl!;
        final posInfo = await _dlna.getPositionInfo(controlUrl);
        final transport = await _dlna.getTransportState(controlUrl);

        var nextStatus = state.status;
        if (transport == 'PLAYING') {
          nextStatus = CastStatus.playing;
        } else if (transport == 'PAUSED_PLAYBACK') {
          nextStatus = CastStatus.paused;
        } else if (transport == 'TRANSITIONING') {
          nextStatus = CastStatus.buffering;
        } else if (transport == 'STOPPED') {
          nextStatus = CastStatus.stopped;
        }

        state = state.copyWith(
          position: posInfo.position,
          duration: posInfo.duration,
          status: nextStatus,
        );

        if (posInfo.duration > Duration.zero) {
          await ref.read(databaseServiceProvider).updateWatchProgress(
                mediaId: mediaId,
                positionMs: posInfo.position.inMilliseconds,
                durationMs: posInfo.duration.inMilliseconds,
              );
        }
      } catch (_) {}
    });
  }

  void _listenNativeEvents(
    Stream<Map<dynamic, dynamic>> stream,
    String mediaId,
  ) {
    _nativeEventSub?.cancel();
    _nativeEventSub = stream.listen((event) async {
      final posMs = (event['positionMs'] as num?)?.toInt() ?? 0;
      final durMs = (event['durationMs'] as num?)?.toInt() ?? 0;
      final statusStr = event['status'] as String? ?? 'playing';

      final mappedStatus = switch (statusStr) {
        'paused' => CastStatus.paused,
        'buffering' => CastStatus.buffering,
        'stopped' => CastStatus.stopped,
        'error' => CastStatus.error,
        _ => CastStatus.playing,
      };

      state = state.copyWith(
        position: Duration(milliseconds: posMs),
        duration: Duration(milliseconds: durMs),
        status: mappedStatus,
      );

      if (durMs > 0) {
        await ref.read(databaseServiceProvider).updateWatchProgress(
              mediaId: mediaId,
              positionMs: posMs,
              durationMs: durMs,
            );
      }
    });
  }

  Future<void> _acquireDiscoveryMulticastLock() async {
    try {
      await _lifecycleChannel.invokeMethod('acquireMulticastLock');
    } catch (_) {}
  }

  Future<void> _releaseDiscoveryMulticastLock() async {
    try {
      await _lifecycleChannel.invokeMethod('releaseMulticastLock');
    } catch (_) {}
  }

  Future<void> _startBackgroundKeepAlive(String title) async {
    try {
      await _lifecycleChannel.invokeMethod('startKeepAlive', {'title': title});
    } catch (_) {}
  }

  Future<void> _stopBackgroundKeepAlive() async {
    try {
      await _lifecycleChannel.invokeMethod('stopKeepAlive');
    } catch (_) {}
  }
}
