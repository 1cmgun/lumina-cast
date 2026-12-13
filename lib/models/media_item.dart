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
    this.originalTitle,
    this.year,
    this.seasonNumber,
    this.episodeNumber,
    this.episodeEndNumber,
    this.tmdbId,
    this.tmdbKind,
    this.metadataSource,
    this.metadataSourceId,
    this.overview,
    this.tagline,
    this.posterUrl,
    this.backdropUrl,
    this.episodeStillUrl,
    this.seasonPosterUrl,
    this.rating,
    this.genres = const [],
    this.castNames = const [],
    this.country,
    this.runtimeMinutes,
    this.totalEpisodes,
    this.airStatus,
    this.matchConfidence,
    this.matchLocked = false,
    this.scraped = false,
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
  final String? originalTitle;
  final int? year;
  final int? seasonNumber;
  final int? episodeNumber;
  final int? episodeEndNumber;

  /// TMDB identifier of the matched movie or show.
  final int? tmdbId;

  /// 'movie' or 'tv' — needed to call the right detail endpoint later.
  final String? tmdbKind;

  /// Which provider produced this match: 'tmdb', 'bangumi' or null (filename
  /// only). Kept as a plain string so the DB stays schema-light.
  final String? metadataSource;

  /// Provider-native id (Bangumi subject id, TMDB id as string).
  final String? metadataSourceId;

  final String? overview;
  final String? tagline;
  final String? posterUrl;
  final String? backdropUrl;
  final String? episodeStillUrl;
  final String? seasonPosterUrl;
  final double? rating;
  final List<String> genres;
  final List<String> castNames;
  final String? country;
  final int? runtimeMinutes;
  final int? totalEpisodes;
  final String? airStatus;

  /// 0..1 confidence of the automatic match, null when never scraped.
  final double? matchConfidence;

  /// True when the user picked the match manually; rescans must not overwrite it.
  final bool matchLocked;

  /// True when metadata came from TMDB (or an NFO) rather than the filename.
  final bool scraped;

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

  String get shortTitle {
    if (title != null && title!.isNotEmpty) return title!;
    return fileName;
  }

  String get episodeCode {
    if (mediaType != MediaType.tvEpisode) return '';
    final s = (seasonNumber ?? 1).toString().padLeft(2, '0');
    final e = (episodeNumber ?? 1).toString().padLeft(2, '0');
    if (episodeEndNumber != null && episodeEndNumber! > (episodeNumber ?? 1)) {
      return 'S${s}E$e-E${episodeEndNumber!.toString().padLeft(2, '0')}';
    }
    return 'S${s}E$e';
  }

  double get watchProgress {
    if (durationMs <= 0) return 0;
    return (positionMs / durationMs).clamp(0.0, 1.0);
  }

  /// Groups episodes of the same show into one card even when a single episode
  /// failed to match, by falling back to the provider id and then to the series
  /// name.
  String get seriesKey {
    if (mediaType != MediaType.tvEpisode) return id;
    if (tmdbKind == 'tv' && tmdbId != null) return 'tv:$tmdbId';
    if (metadataSourceId != null && metadataSource != null) {
      return 'src:$metadataSource:$metadataSourceId';
    }
    final name = (seriesName ?? title ?? fileName).toLowerCase().trim();
    return 'name:$name';
  }

  /// Groups different encodes of the same movie (1080p / 4K / remux) into a
  /// single library entry.
  String get versionKey {
    if (mediaType == MediaType.tvEpisode) return seriesKey;
    if (tmdbKind == 'movie' && tmdbId != null) return 'movie:$tmdbId';
    if (metadataSourceId != null && metadataSource != null) {
      return 'src:$metadataSource:$metadataSourceId';
    }
    final name = (title ?? fileName).toLowerCase().trim();
    return 'movie:$name:${year ?? ''}';
  }

  String get qualityLabel {
    final lower = fileName.toLowerCase();
    if (lower.contains('2160p') || lower.contains('4k')) return '4K';
    if (lower.contains('1080p')) return '1080p';
    if (lower.contains('720p')) return '720p';
    if (lower.contains('remux')) return 'REMUX';
    return extension.toUpperCase();
  }

  MediaItem copyWith({
    int? fileSize,
    MediaType? mediaType,
    String? title,
    String? seriesName,
    String? originalTitle,
    int? year,
    int? seasonNumber,
    int? episodeNumber,
    int? episodeEndNumber,
    int? tmdbId,
    String? tmdbKind,
    String? metadataSource,
    String? metadataSourceId,
    String? overview,
    String? tagline,
    String? posterUrl,
    String? backdropUrl,
    String? episodeStillUrl,
    String? seasonPosterUrl,
    double? rating,
    List<String>? genres,
    List<String>? castNames,
    String? country,
    int? runtimeMinutes,
    int? totalEpisodes,
    String? airStatus,
    double? matchConfidence,
    bool? matchLocked,
    bool? scraped,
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
      fileSize: fileSize ?? this.fileSize,
      mediaType: mediaType ?? this.mediaType,
      title: title ?? this.title,
      seriesName: seriesName ?? this.seriesName,
      originalTitle: originalTitle ?? this.originalTitle,
      year: year ?? this.year,
      seasonNumber: seasonNumber ?? this.seasonNumber,
      episodeNumber: episodeNumber ?? this.episodeNumber,
      episodeEndNumber: episodeEndNumber ?? this.episodeEndNumber,
      tmdbId: tmdbId ?? this.tmdbId,
      tmdbKind: tmdbKind ?? this.tmdbKind,
      metadataSource: metadataSource ?? this.metadataSource,
      metadataSourceId: metadataSourceId ?? this.metadataSourceId,
      overview: overview ?? this.overview,
      tagline: tagline ?? this.tagline,
      posterUrl: posterUrl ?? this.posterUrl,
      backdropUrl: backdropUrl ?? this.backdropUrl,
      episodeStillUrl: episodeStillUrl ?? this.episodeStillUrl,
      seasonPosterUrl: seasonPosterUrl ?? this.seasonPosterUrl,
      rating: rating ?? this.rating,
      genres: genres ?? this.genres,
      castNames: castNames ?? this.castNames,
      country: country ?? this.country,
      runtimeMinutes: runtimeMinutes ?? this.runtimeMinutes,
      totalEpisodes: totalEpisodes ?? this.totalEpisodes,
      airStatus: airStatus ?? this.airStatus,
      matchConfidence: matchConfidence ?? this.matchConfidence,
      matchLocked: matchLocked ?? this.matchLocked,
      scraped: scraped ?? this.scraped,
      subtitles: subtitles ?? this.subtitles,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      lastWatchedAt: lastWatchedAt ?? this.lastWatchedAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
