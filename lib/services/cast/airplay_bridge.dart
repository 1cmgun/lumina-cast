import 'dart:io';

import 'package:flutter/services.dart';

class AirPlayBridge {
  static const MethodChannel _channel = MethodChannel('com.luminacast/airplay');
  static const EventChannel _events =
      EventChannel('com.luminacast/airplay_events');

  bool get isSupported => Platform.isIOS || Platform.isMacOS;

  Stream<Map<dynamic, dynamic>> get events {
    if (!isSupported) return const Stream.empty();
    return _events
        .receiveBroadcastStream()
        .map((e) => (e as Map<dynamic, dynamic>));
  }

  Future<void> showRoutePickerAndPlay({
    required String url,
    required String title,
    int startPositionMs = 0,
  }) async {
    if (!isSupported) {
      throw UnsupportedError('AirPlay 仅支持 iOS / macOS 设备');
    }
    await _channel.invokeMethod('playViaAirPlay', {
      'url': url,
      'title': title,
      'startPositionMs': startPositionMs,
    });
  }

  Future<void> play() async {
    if (!isSupported) return;
    await _channel.invokeMethod('play');
  }

  Future<void> pause() async {
    if (!isSupported) return;
    await _channel.invokeMethod('pause');
  }

  Future<void> seek(Duration position) async {
    if (!isSupported) return;
    await _channel.invokeMethod('seek', {'positionMs': position.inMilliseconds});
  }

  Future<void> stop() async {
    if (!isSupported) return;
    await _channel.invokeMethod('stop');
  }
}
