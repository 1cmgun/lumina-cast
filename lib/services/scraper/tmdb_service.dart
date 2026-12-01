import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import '../../models/media_item.dart';
import '../../models/webdav_source.dart';
import '../storage/database_service.dart';
import '../webdav/webdav_client.dart';
import 'media_name_parser.dart';

final tmdbServiceProvider = Provider<TmdbService>((ref) {
  return TmdbService(ref.read(databaseServiceProvider));
});

final librarySyncServiceProvider = Provider<LibrarySyncService>((ref) {
  return LibrarySyncService(
    db: ref.read(databaseServiceProvider),
    tmdb: ref.read(tmdbServiceProvider),
  );
});

class TmdbService {
  TmdbService(this._db);

  final DatabaseService _db;
  final Map<String, _ScrapedMetadata> _cache = {};

  Future<_ScrapedMetadata?> scrape(ParsedMediaName parsed) async {
    final apiKey = await _db.getTmdbApiKey();
    if (apiKey.isEmpty) return null;

    final cacheKey =
        '${parsed.mediaType.name}:${parsed.queryTitle}:${parsed.year ?? ""}:${parsed.seasonNumber ?? ""}:${parsed.episodeNumber ?? ""}';
    if (_cache.containsKey(cacheKey)) {
      return _cache[cacheKey];
    }

    try {
      _ScrapedMetadata? meta;
      if (parsed.mediaType == MediaType.tvEpisode) {
        meta = await _searchTv(
          apiKey: apiKey,
          query: parsed.queryTitle,
          season: parsed.seasonNumber ?? 1,
          episode: parsed.episodeNumber ?? 1,
        );
      } else {
        meta = await _searchMovie(
          apiKey: apiKey,
          query: parsed.queryTitle,
          year: parsed.year,
        );
      }
      if (meta != null) {
        _cache[cacheKey] = meta;
      }
      return meta;
    } catch (_) {
      return null;
    }
  }

  Future<_ScrapedMetadata?> _searchMovie({
    required String apiKey,
    required String query,
    int? year,
  }) async {
    final params = <String, String>{
      'api_key': apiKey,
      'query': query,
      'language': 'zh-CN',
      if (year != null) 'year': year.toString(),
    };
    final uri = Uri.parse('${AppConstants.tmdbBaseUrl}/search/movie')
        .replace(queryParameters: params);
    final resp = await http.get(uri).timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) return null;

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final results = data['results'] as List<dynamic>? ?? [];
    if (results.isEmpty) return null;

    final first = results.first as Map<String, dynamic>;
    final posterPath = first['poster_path'] as String?;
    final backdropPath = first['backdrop_path'] as String?;
    final releaseDate = first['release_date'] as String?;
    final parsedYear = (releaseDate != null && releaseDate.length >= 4)
        ? int.tryParse(releaseDate.substring(0, 4))
        : year;

    return _ScrapedMetadata(
      tmdbId: first['id'] as int?,
      title: first['title'] as String? ?? query,
      year: parsedYear,
      overview: first['overview'] as String?,
      posterUrl: posterPath != null
          ? '${AppConstants.tmdbImageBaseUrl}/w500$posterPath'
          : null,
      backdropUrl: backdropPath != null
          ? '${AppConstants.tmdbImageBaseUrl}/w1280$backdropPath'
          : null,
      rating: (first['vote_average'] as num?)?.toDouble(),
    );
  }

  Future<_ScrapedMetadata?> _searchTv({
    required String apiKey,
    required String query,
    required int season,
    required int episode,
  }) async {
    final uri = Uri.parse('${AppConstants.tmdbBaseUrl}/search/tv').replace(
      queryParameters: {
        'api_key': apiKey,
        'query': query,
        'language': 'zh-CN',
      },
    );
    final resp = await http.get(uri).timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) return null;

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final results = data['results'] as List<dynamic>? ?? [];
    if (results.isEmpty) return null;

    final show = results.first as Map<String, dynamic>;
    final tvId = show['id'] as int?;
    final showName = show['name'] as String? ?? query;
    final posterPath = show['poster_path'] as String?;
    final backdropPath = show['backdrop_path'] as String?;
    final firstAir = show['first_air_date'] as String?;
    final parsedYear = (firstAir != null && firstAir.length >= 4)
        ? int.tryParse(firstAir.substring(0, 4))
        : null;

    String? episodeTitle;
    String? episodeOverview = show['overview'] as String?;
    if (tvId != null) {
      final epUri = Uri.parse(
        '${AppConstants.tmdbBaseUrl}/tv/$tvId/season/$season/episode/$episode',
      ).replace(queryParameters: {'api_key': apiKey, 'language': 'zh-CN'});
      final epResp = await http.get(epUri).timeout(const Duration(seconds: 8));
      if (epResp.statusCode == 200) {
        final epData = jsonDecode(epResp.body) as Map<String, dynamic>;
        episodeTitle = epData['name'] as String?;
        final ov = epData['overview'] as String?;
        if (ov != null && ov.isNotEmpty) episodeOverview = ov;
      }
    }

    return _ScrapedMetadata(
      tmdbId: tvId,
      title: episodeTitle ?? showName,
      seriesName: showName,
      year: parsedYear,
      overview: episodeOverview,
      posterUrl: posterPath != null
          ? '${AppConstants.tmdbImageBaseUrl}/w500$posterPath'
          : null,
      backdropUrl: backdropPath != null
          ? '${AppConstants.tmdbImageBaseUrl}/w1280$backdropPath'
          : null,
      rating: (show['vote_average'] as num?)?.toDouble(),
    );
  }
}

class _ScrapedMetadata {
  const _ScrapedMetadata({
    this.tmdbId,
    this.title,
    this.seriesName,
    this.year,
    this.overview,
    this.posterUrl,
    this.backdropUrl,
    this.rating,
  });

  final int? tmdbId;
  final String? title;
  final String? seriesName;
  final int? year;
  final String? overview;
  final String? posterUrl;
  final String? backdropUrl;
  final double? rating;
}

class LibrarySyncService {
  LibrarySyncService({
    required this.db,
    required this.tmdb,
  });

  final DatabaseService db;
  final TmdbService tmdb;
  final _uuid = const Uuid();

  Future<int> syncSource(
    WebDavSource source, {
    void Function(String status)? onProgress,
  }) async {
    final password = await db.getSourcePassword(source.id);
    final client = WebDavClient(source: source, password: password);
    try {
      onProgress?.call('正在扫描 ${source.name} 目录...');
      final discovered = await client.scanVideosRecursively();
      final items = <MediaItem>[];

      for (var i = 0; i < discovered.length; i++) {
        final d = discovered[i];
        final segments =
            d.video.path.split('/').where((s) => s.isNotEmpty).toList();
        final parentFolder =
            segments.length >= 2 ? segments[segments.length - 2] : null;
        final parsed = MediaNameParser.parse(
          d.video.name,
          parentFolderName: parentFolder,
        );

        onProgress?.call('刮削 (${i + 1}/${discovered.length}): ${parsed.queryTitle}');
        final meta = await tmdb.scrape(parsed);

        items.add(
          MediaItem(
            id: _uuid.v5(Namespace.url.value, '${source.id}:${d.video.path}'),
            sourceId: source.id,
            remotePath: d.video.path,
            fileName: d.video.name,
            extension: d.video.extension,
            fileSize: d.video.size,
            mediaType: parsed.mediaType,
            title: meta?.title ?? parsed.queryTitle,
            seriesName: meta?.seriesName ??
                (parsed.mediaType == MediaType.tvEpisode
                    ? parsed.queryTitle
                    : null),
            year: meta?.year ?? parsed.year,
            seasonNumber: parsed.seasonNumber,
            episodeNumber: parsed.episodeNumber,
            tmdbId: meta?.tmdbId,
            overview: meta?.overview,
            posterUrl: meta?.posterUrl,
            backdropUrl: meta?.backdropUrl,
            rating: meta?.rating,
            subtitles: d.subtitles,
            updatedAt: DateTime.now(),
          ),
        );
      }

      await db.upsertMediaItems(items);
      return items.length;
    } finally {
      client.close();
    }
  }
}
