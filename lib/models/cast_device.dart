enum CastProtocol {
  dlna,
  airplay,
  chromecast,
}

enum CastStatus {
  idle,
  connecting,
  buffering,
  playing,
  paused,
  stopped,
  error,
}

enum CastStreamMode {
  auto,
  directProxy,
  hlsTranscode,
}

class CastDevice {
  const CastDevice({
    required this.id,
    required this.name,
    required this.protocol,
    this.host,
    this.modelName,
    this.locationUrl,
    this.avTransportControlUrl,
    this.renderingControlUrl,
  });

  final String id;
  final String name;
  final CastProtocol protocol;
  final String? host;
  final String? modelName;
  final String? locationUrl;
  final String? avTransportControlUrl;
  final String? renderingControlUrl;

  String get protocolLabel {
    switch (protocol) {
      case CastProtocol.dlna:
        return 'DLNA';
      case CastProtocol.airplay:
        return 'AirPlay';
      case CastProtocol.chromecast:
        return 'Chromecast';
    }
  }
}

class CastSessionState {
  const CastSessionState({
    this.activeDevice,
    this.mediaTitle,
    this.posterUrl,
    this.mediaId,
    this.status = CastStatus.idle,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.volume = 50,
    this.streamMode = CastStreamMode.auto,
    this.activeStreamUrl,
    this.mediaMimeType,
    this.subtitleUrl,
    this.errorMessage,
  });

  final CastDevice? activeDevice;
  final String? mediaTitle;
  final String? posterUrl;
  final String? mediaId;
  final CastStatus status;
  final Duration position;
  final Duration duration;
  final int volume;
  final CastStreamMode streamMode;
  final String? activeStreamUrl;
  final String? mediaMimeType;
  final String? subtitleUrl;
  final String? errorMessage;

  bool get isActive =>
      activeDevice != null &&
      status != CastStatus.idle &&
      status != CastStatus.stopped;

  CastSessionState copyWith({
    CastDevice? activeDevice,
    bool clearDevice = false,
    String? mediaTitle,
    String? posterUrl,
    String? mediaId,
    CastStatus? status,
    Duration? position,
    Duration? duration,
    int? volume,
    CastStreamMode? streamMode,
    String? activeStreamUrl,
    String? mediaMimeType,
    String? subtitleUrl,
    String? errorMessage,
    bool clearError = false,
  }) {
    return CastSessionState(
      activeDevice: clearDevice ? null : (activeDevice ?? this.activeDevice),
      mediaTitle: mediaTitle ?? this.mediaTitle,
      posterUrl: posterUrl ?? this.posterUrl,
      mediaId: mediaId ?? this.mediaId,
      status: status ?? this.status,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      volume: volume ?? this.volume,
      streamMode: streamMode ?? this.streamMode,
      activeStreamUrl: activeStreamUrl ?? this.activeStreamUrl,
      mediaMimeType: mediaMimeType ?? this.mediaMimeType,
      subtitleUrl: subtitleUrl ?? this.subtitleUrl,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}
