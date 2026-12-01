enum MediaType {
  movie,
  tvEpisode,
  unknown,
}

class SubtitleTrackInfo {
  const SubtitleTrackInfo({
    required this.name,
    required this.remotePath,
    required this.extension,
    this.language = 'und',
  });

  final String name;
  final String remotePath;
  final String extension;
  final String language;

  Map<String, dynamic> toJson() => {
        'name': name,
        'remotePath': remotePath,
        'extension': extension,
        'language': language,
      };

  factory SubtitleTrackInfo.fromJson(Map<String, dynamic> json) {
    return SubtitleTrackInfo(
      name: json['name'] as String,
      remotePath: json['remotePath'] as String,
      extension: json['extension'] as String,
      language: json['language'] as String? ?? 'und',
    );
  }
}

class MediaItem {
  const MediaItem({
    required this.id,
    required this.sourceId,
    required this.remotePath,
    required this.fileName,
    required this.extension,
    this.fileSize = 0,
    this.mediaType = MediaType.unknown,
    this.title,
    this.seriesName,
    this.year,
    this.seasonNumber,
    this.episodeNumber,
    this.tmdbId,
    this.overview,
    this.posterUrl,
    this.backdropUrl,
    this.rating,
    this.subtitles = const [],
    this.positionMs = 0,
    this.durationMs = 0,
    this.lastWatchedAt,
    this.updatedAt,
  });

  final String id;
  final String sourceId;
  final String remotePath;
  final String fileName;
  final String extension;
  final int fileSize;
  final MediaType mediaType;
  final String? title;
  final String? seriesName;
  final int? year;
  final int? seasonNumber;
  final int? episodeNumber;
  final int? tmdbId;
  final String? overview;
  final String? posterUrl;
  final String? backdropUrl;
  final double? rating;
  final List<SubtitleTrackInfo> subtitles;
  final int positionMs;
  final int durationMs;
  final DateTime? lastWatchedAt;
  final DateTime? updatedAt;

  String get displayTitle {
    if (mediaType == MediaType.tvEpisode && seriesName != null) {
      final s = seasonNumber?.toString().padLeft(2, '0') ?? '01';
      final e = episodeNumber?.toString().padLeft(2, '0') ?? '01';
      final epTitle = (title != null && title!.isNotEmpty) ? ' · $title' : '';
      return '$seriesName S${s}E$e$epTitle';
    }
    return (title != null && title!.isNotEmpty) ? title! : fileName;
  }

  double get watchProgress {
    if (durationMs <= 0) return 0;
    return (positionMs / durationMs).clamp(0.0, 1.0);
  }

  MediaItem copyWith({
    MediaType? mediaType,
    String? title,
    String? seriesName,
    int? year,
    int? seasonNumber,
    int? episodeNumber,
    int? tmdbId,
    String? overview,
    String? posterUrl,
    String? backdropUrl,
    double? rating,
    List<SubtitleTrackInfo>? subtitles,
    int? positionMs,
    int? durationMs,
    DateTime? lastWatchedAt,
    DateTime? updatedAt,
  }) {
    return MediaItem(
      id: id,
      sourceId: sourceId,
      remotePath: remotePath,
      fileName: fileName,
      extension: extension,
      fileSize: fileSize,
      mediaType: mediaType ?? this.mediaType,
      title: title ?? this.title,
      seriesName: seriesName ?? this.seriesName,
      year: year ?? this.year,
      seasonNumber: seasonNumber ?? this.seasonNumber,
      episodeNumber: episodeNumber ?? this.episodeNumber,
      tmdbId: tmdbId ?? this.tmdbId,
      overview: overview ?? this.overview,
      posterUrl: posterUrl ?? this.posterUrl,
      backdropUrl: backdropUrl ?? this.backdropUrl,
      rating: rating ?? this.rating,
      subtitles: subtitles ?? this.subtitles,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      lastWatchedAt: lastWatchedAt ?? this.lastWatchedAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
