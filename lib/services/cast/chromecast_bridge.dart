import 'package:flutter/services.dart';

import '../../models/cast_device.dart';

class ChromecastBridge {
  static const MethodChannel _channel =
      MethodChannel('com.luminacast/chromecast');
  static const EventChannel _events =
      EventChannel('com.luminacast/chromecast_events');

  Stream<Map<dynamic, dynamic>> get events {
    return _events
        .receiveBroadcastStream()
        .map((e) => (e as Map<dynamic, dynamic>));
  }

  Future<List<CastDevice>> discoverDevices() async {
    try {
      final rawList =
          await _channel.invokeListMethod<Map<dynamic, dynamic>>('discover');
      if (rawList == null) return [];
      return rawList
          .map(
            (m) => CastDevice(
              id: m['id'] as String? ?? '',
              name: m['name'] as String? ?? 'Chromecast',
              protocol: CastProtocol.chromecast,
              host: m['host'] as String?,
              modelName: m['modelName'] as String?,
            ),
          )
          .where((d) => d.id.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> loadMedia({
    required String deviceId,
    required String url,
    required String title,
    required String mimeType,
    String? posterUrl,
    String? subtitleUrl,
    int startPositionMs = 0,
  }) async {
    await _channel.invokeMethod('loadMedia', {
      'deviceId': deviceId,
      'url': url,
      'title': title,
      'mimeType': mimeType,
      'posterUrl': posterUrl,
      'subtitleUrl': subtitleUrl,
      'startPositionMs': startPositionMs,
    });
  }

  Future<void> play() => _channel.invokeMethod('play');
  Future<void> pause() => _channel.invokeMethod('pause');
  Future<void> stop() => _channel.invokeMethod('stop');
  Future<void> seek(Duration position) =>
      _channel.invokeMethod('seek', {'positionMs': position.inMilliseconds});
  Future<void> setVolume(int volume) =>
      _channel.invokeMethod('setVolume', {'volume': volume.clamp(0, 100)});
}
