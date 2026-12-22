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
    // 用户可能填的是 host:port 而非完整的 description.xml 地址：
    // 先走一次单播 M-SEARCH 把 LOCATION 探出来，再按常规读取设备描述。
    var dev = await _ssdp.probeLocationUrl(locationUrl);
    dev ??= await _ssdp.probeHostByUnicast(locationUrl);
    if (dev == null) return null;

    final CastDevice resolved = dev;
    final current = ref.read(discoveredDevicesProvider);
    final updated = [
      ...current.where((d) => d.id != resolved.id),
      resolved,
    ];
    ref.read(discoveredDevicesProvider.notifier).state = updated;
    return dev;
  }

  Future<void> startCasting({
    required CastDevice device,
    required MediaItem item,
    Duration? startFrom,
    CastStreamMode streamMode = CastStreamMode.auto,
    int? subtitleIndex,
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
      // Only the subtitle the user picked travels with the cast; renderers that
      // do not understand CaptionInfoEx will simply ignore it.
      final subtitleUrl = (subtitleIndex != null &&
              subtitleIndex >= 0 &&
              subtitleIndex < registered.subtitleUrls.length)
          ? registered.subtitleUrls[subtitleIndex]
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
          _probeDuration(device, item);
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
        mediaMimeType: registered.mimeType,
        subtitleUrl: subtitleUrl,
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
          try {
            await _dlna.seek(controlUrl, target);
          } catch (_) {
            // 部分渲染器在 PLAYING 状态下拒绝 REL_TIME，先暂停再跳转后恢复。
            await _dlna.pause(controlUrl);
            await Future<void>.delayed(const Duration(milliseconds: 200));
            await _dlna.seek(controlUrl, target);
            if (wasPlaying) await _dlna.play(controlUrl);
          }
          _verifySeek(device, target, wasPlaying);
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

  /// 有的渲染器对 Seek 回 200 却根本没跳转。这里回读真实位置校验一次，
  /// 偏差过大就改用「暂停 → 跳转 → 播放」重试；仍不生效则重建播放会话。
  void _verifySeek(CastDevice device, Duration target, bool wasPlaying) {
    final controlUrl = device.avTransportControlUrl;
    if (controlUrl == null) return;

    Future<void>.delayed(const Duration(milliseconds: 1600), () async {
      try {
        final info = await _dlna.getPositionInfo(controlUrl);
        if ((info.position - target).inSeconds.abs() <= 20) return;

        await _dlna.pause(controlUrl);
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await _dlna.seek(controlUrl, target);
        if (wasPlaying) await _dlna.play(controlUrl);

        await Future<void>.delayed(const Duration(milliseconds: 1500));
        final retry = await _dlna.getPositionInfo(controlUrl);
        if ((retry.position - target).inSeconds.abs() <= 20) return;

        // 接收端忽略了 Seek：断开重投，从目标位置重新起播。
        final rebuilt = await _rebuildSession(device, target);
        if (!rebuilt) {
          state = state.copyWith(
            errorMessage: '该设备未响应跳转请求，可能不支持 DLNA 进度控制',
          );
        }
      } catch (_) {}
    });
  }

  /// 通过 Stop → SetAVTransportURI → Play → Seek 重建播放会话。
  /// 部分接收端（如电视盒子上的 AirPin）只在全新会话里接受跳转。
  Future<bool> _rebuildSession(CastDevice device, Duration target) async {
    final controlUrl = device.avTransportControlUrl;
    final url = state.activeStreamUrl;
    final title = state.mediaTitle;
    if (controlUrl == null || url == null || title == null) return false;

    final seq = ++_seekSeq;
    _isSeeking = true;
    state = state.copyWith(status: CastStatus.connecting, clearError: true);
    try {
      await _dlna.stop(controlUrl);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await _dlna.setAVTransportURI(
        controlUrl: controlUrl,
        mediaUrl: url,
        title: title,
        mimeType: state.mediaMimeType ?? 'video/mp4',
        subtitleUrl: state.subtitleUrl,
      );
      await _dlna.play(controlUrl);
      await Future<void>.delayed(const Duration(milliseconds: 900));
      try {
        await _dlna.seek(controlUrl, target);
      } catch (_) {}

      await Future<void>.delayed(const Duration(milliseconds: 1200));
      final info = await _dlna.getPositionInfo(controlUrl);
      if ((info.position - target).inSeconds.abs() <= 30) {
        state = state.copyWith(position: target, status: CastStatus.playing);
        return true;
      }
      state = state.copyWith(status: CastStatus.playing);
    } catch (_) {
      state = state.copyWith(status: CastStatus.playing);
    } finally {
      if (_seekSeq == seq) _isSeeking = false;
    }
    return false;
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

  /// 主动补全总时长：本地数据库没记录、渲染器又不报 TrackDuration 时，
  /// 用 GetMediaInfo 的 MediaDuration 兜底，保证进度条可拖动。
  void _probeDuration(CastDevice device, MediaItem item) {
    Future<void>.delayed(const Duration(seconds: 3), () async {
      if (state.activeDevice?.id != device.id) return;
      if (state.duration > Duration.zero) return;
      final controlUrl = device.avTransportControlUrl;
      if (controlUrl == null) return;
      try {
        final probed = await _dlna.getMediaDuration(controlUrl);
        if (probed > Duration.zero && state.activeDevice?.id == device.id) {
          state = state.copyWith(duration: probed);
          return;
        }
      } catch (_) {}
      if (item.durationMs > 0 && state.activeDevice?.id == device.id) {
        state = state.copyWith(
          duration: Duration(milliseconds: item.durationMs),
        );
      }
    });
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
          // 渲染器常把 TrackDuration 报成 00:00:00，不能让它把已知时长清零，
          // 否则手机端进度条会变成禁用状态。
          duration: posInfo.duration > Duration.zero
              ? posInfo.duration
              : state.duration,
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
