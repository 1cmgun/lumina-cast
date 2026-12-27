import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import '../../models/media_item.dart';
import '../../models/webdav_source.dart';
import '../storage/database_service.dart';
import '../webdav/webdav_client.dart';
import 'bangumi_service.dart';
import 'media_name_parser.dart';
import 'metadata_source.dart';
import 'title_matcher.dart';

export 'title_matcher.dart' show NfoMetadata, TitleMatcher;

export 'metadata_source.dart'
    show
        MetadataCandidate,
        MetadataException,
        MetadataProvider,
        MetadataProviderLabel,
        MetadataSource,
        ScrapeResult,
        ScrapeRouter,
        ScrapeSourceMode,
        ScrapeSourceModeLabel;

final tmdbServiceProvider = Provider<TmdbService>((ref) {
  return TmdbService(ref.read(databaseServiceProvider));
});

final bangumiServiceProvider = Provider<BangumiService>((ref) {
  return BangumiService();
});

/// Resolves the provider order for one file, honouring the saved mode.
final scrapeSourceModeProvider =
    FutureProvider<ScrapeSourceMode>((ref) async {
  return ref.read(databaseServiceProvider).getScrapeSourceMode();
});

final librarySyncServiceProvider = Provider<LibrarySyncService>((ref) {
  return LibrarySyncService(
    db: ref.read(databaseServiceProvider),
    tmdb: ref.read(tmdbServiceProvider),
    bangumi: ref.read(bangumiServiceProvider),
  );
});

/// Kept as an alias so existing call sites keep compiling.
typedef TmdbException = MetadataException;

/// Backwards-compatible alias: the manual match screen and library provider
/// still talk about `TmdbCandidate`, which is now provider-agnostic.
typedef TmdbCandidate = MetadataCandidate;

class _ConcurrencyLimiter {
  _ConcurrencyLimiter(this.maxConcurrent);

  final int maxConcurrent;
  int _active = 0;
  final List<Completer<void>> _queue = [];

  Future<T> run<T>(Future<T> Function() task) async {
    if (_active >= maxConcurrent) {
      final completer = Completer<void>();
      _queue.add(completer);
      await completer.future;
    }
    _active++;
    try {
      return await task();
    } finally {
      _active--;
      if (_queue.isNotEmpty) {
        final next = _queue.removeAt(0);
        if (!next.isCompleted) next.complete();
      }
    }
  }
}

/// Outcome of a TMDB credential probe.
///
/// [reachable] is false when the request never got a usable HTTP response
/// (timeout / DNS / TLS); [ok] is true only when TMDB accepted the key.
class CredentialCheck {
  const CredentialCheck({
    required this.ok,
    required this.reachable,
    this.statusCode,
  });

  final bool ok;
  final bool reachable;
  final int? statusCode;
}

class TmdbService implements MetadataSource {
  TmdbService(this._db);

  final DatabaseService _db;
  final http.Client _client = http.Client();
  final _ConcurrencyLimiter _limiter = _ConcurrencyLimiter(4);
  String? _cachedKey;
  String? _cachedBaseUrl;

  @override
  MetadataProvider get provider => MetadataProvider.tmdb;

  Future<String> _apiKey() async {
    if (_cachedKey == null) {
      _cachedKey = await _db.getTmdbApiKey();
    }
    return _cachedKey ?? '';
  }

  /// Base URL for API calls. Users behind the GFW can point this at a mirror.
  Future<String> _baseUrl() async {
    if (_cachedBaseUrl == null) {
      final custom = (await _db.getTmdbBaseUrl()).trim();
      _cachedBaseUrl = custom.isEmpty
          ? AppConstants.tmdbBaseUrl
          : custom.replaceAll(RegExp(r'/+$'), '');
    }
    return _cachedBaseUrl!;
  }

  /// Images live on a different host; derive it from a mirror when possible,
  /// otherwise fall back to the official CDN.
  Future<String> _imageBaseUrl() async {
    final base = await _baseUrl();
    if (base == AppConstants.tmdbBaseUrl) {
      return AppConstants.tmdbImageBaseUrl;
    }
    // Mirrors that proxy api.themoviedb.org usually also proxy image.tmdb.org
    // under the same host, so swap the prefix and keep the /t/p suffix.
    return base.replaceFirst(RegExp(r'/3/?$'), '') + '/t/p';
  }

  @override
  Future<bool> isConfigured() async => (await _apiKey()).isNotEmpty;

  void invalidateKey() {
    _cachedKey = null;
    _cachedBaseUrl = null;
  }

  @override
  Future<bool> validateCredentials(String apiKey) async =>
      (await checkCredentials(apiKey)).reachable;

  /// Checks an API key while telling "the key is wrong" (401/403, or the
  /// endpoint answered with an error body) apart from "could not reach TMDB"
  /// (timeout, DNS, TLS, a mirror that is down). The two need different
  /// messages in the UI: a network failure is not the user's typing.
  Future<CredentialCheck> checkCredentials(String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      return const CredentialCheck(ok: false, reachable: true);
    }
    try {
      final base = await _baseUrl();
      final uri = Uri.parse('$base/configuration')
          .replace(queryParameters: {'api_key': trimmed});
      final resp =
          await _client.get(uri).timeout(const Duration(seconds: 10));
      if (resp.statusCode == 200) {
        return const CredentialCheck(ok: true, reachable: true);
      }
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        return CredentialCheck(
          ok: false,
          reachable: true,
          statusCode: resp.statusCode,
        );
      }
      // 404 / 5xx on a mirror usually means the mirror is broken, not the key.
      return CredentialCheck(
        ok: false,
        reachable: resp.statusCode == 404,
        statusCode: resp.statusCode,
      );
    } catch (_) {
      return const CredentialCheck(ok: false, reachable: false);
    }
  }

  Future<Map<String, dynamic>?> _get(
    String path,
    Map<String, String> params, {
    bool useCache = true,
  }) async {
    final key = await _apiKey();
    if (key.isEmpty) {
      throw const MetadataException('未配置 TMDB API Key');
    }

    final cacheKey = '$path?${_canonical(params)}';
    if (useCache) {
      final cached = await _db.getScrapeCache(cacheKey);
      if (cached != null) {
        if (cached['__negative'] == true) return null;
        return cached;
      }
    }

    final base = await _baseUrl();
    final allParams = <String, String>{'api_key': key};
    allParams.addAll(params);
    final uri = Uri.parse('$base$path').replace(queryParameters: allParams);

    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        final resp = await _limiter.run(
          () => _client.get(uri).timeout(const Duration(seconds: 12)),
        );
        if (resp.statusCode == 200) {
          final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
          if (decoded is Map<String, dynamic>) {
            if (useCache) await _db.putScrapeCache(cacheKey, decoded);
            return decoded;
          }
          return null;
        }
        if (resp.statusCode == 429) {
          final header = resp.headers['retry-after'];
          final wait = int.tryParse(header ?? '') ?? (2 + attempt * 2);
          await Future<void>.delayed(Duration(seconds: wait.clamp(1, 10)));
          continue;
        }
        if (resp.statusCode == 401) {
          throw const MetadataException('TMDB API Key 无效或已失效', 401);
        }
        if (resp.statusCode == 404) {
          if (useCache) {
            await _db.putScrapeCache(cacheKey, const {'__negative': true});
          }
          return null;
        }
        if (resp.statusCode >= 500) {
          await Future<void>.delayed(
              Duration(milliseconds: 400 * (attempt + 1)));
          continue;
        }
        return null;
      } on MetadataException {
        rethrow;
      } catch (_) {
        if (attempt == 3) return null;
        await Future<void>.delayed(
            Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    return null;
  }

  String _canonical(Map<String, String> params) {
    final keys = params.keys.toList()..sort();
    return keys.map((k) => '$k=${params[k]}').join('&');
  }

  /// Fetches zh-CN first, then backfills empty fields from en-US.
  Future<Map<String, dynamic>?> _getLocalized(
    String path,
    Map<String, String> params,
  ) async {
    final zh = await _get(path, {...params, 'language': 'zh-CN'});
    if (zh == null) return null;
    if (_isFilled(zh['overview'])) return zh;

    final en = await _get(path, {...params, 'language': 'en-US'});
    if (en == null) return zh;

    final merged = Map<String, dynamic>.from(zh);
    for (final entry in en.entries) {
      final current = merged[entry.key];
      final empty = current == null ||
          (current is String && current.trim().isEmpty) ||
          (current is List && current.isEmpty);
      if (empty) merged[entry.key] = entry.value;
    }
    return merged;
  }

  bool _isFilled(Object? value) {
    if (value == null) return false;
    if (value is String) return value.trim().isNotEmpty;
    if (value is List) return value.isNotEmpty;
    return true;
  }

  /// Searches TMDB and returns scored candidates, best first.
  Future<List<TmdbCandidate>> searchCandidates({
    required String query,
    String? kind,
    int? year,
    bool allowYearFallback = true,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final endpoints = <String>[];
    if (kind == 'movie') {
      endpoints.add('/search/movie');
    } else if (kind == 'tv') {
      endpoints.add('/search/tv');
    } else {
      endpoints.add('/search/movie');
      endpoints.add('/search/tv');
    }

    final imageBase = await _imageBaseUrl();
    var results = await _searchEndpoints(
      endpoints: endpoints,
      query: trimmed,
      year: year,
      imageBase: imageBase,
    );

    // A wrong year in the file name must never hide the right title.
    if (results.isEmpty && year != null && allowYearFallback) {
      results = await _searchEndpoints(
        endpoints: endpoints,
        query: trimmed,
        year: null,
        imageBase: imageBase,
      );
    }
    return results;
  }

  Future<List<TmdbCandidate>> _searchEndpoints({
    required List<String> endpoints,
    required String query,
    required String imageBase,
    int? year,
  }) async {
    final results = <TmdbCandidate>[];
    for (final endpoint in endpoints) {
      final params = <String, String>{
        'query': query,
        'language': 'zh-CN',
        'include_adult': 'false',
      };
      if (year != null && endpoint == '/search/movie') {
        params['year'] = '$year';
      }
      Map<String, dynamic>? data;
      try {
        data = await _get(endpoint, params);
      } on MetadataException {
        rethrow;
      } catch (_) {
        data = null;
      }
      if (data == null) continue;

      final list = data['results'];
      if (list is! List) continue;
      final isMovie = endpoint == '/search/movie';
      for (final raw in list) {
        if (raw is! Map) continue;
        final map = raw.cast<String, dynamic>();
        final id = (map['id'] as num?)?.toInt();
        if (id == null) continue;
        final title = isMovie
            ? (map['title'] as String? ?? map['original_title'] as String? ?? '')
            : (map['name'] as String? ?? map['original_name'] as String? ?? '');
        if (title.isEmpty) continue;
        final date = isMovie
            ? map['release_date'] as String?
            : map['first_air_date'] as String?;
        final candidateYear = _yearOf(date);
        final popularity = (map['popularity'] as num?)?.toDouble() ?? 0;
        final score = TitleMatcher.score(
          query: query,
          title: title,
          originalTitle: isMovie
              ? map['original_title'] as String?
              : map['original_name'] as String?,
          queryYear: year,
          candidateYear: candidateYear,
          popularity: popularity,
        );
        results.add(
          MetadataCandidate(
            provider: MetadataProvider.tmdb,
            id: id,
            kind: isMovie ? 'movie' : 'tv',
            title: title,
            originalTitle: isMovie
                ? map['original_title'] as String?
                : map['original_name'] as String?,
            year: candidateYear,
            posterUrl: _image(map['poster_path'], 'w342', imageBase),
            backdropUrl: _image(map['backdrop_path'], 'w780', imageBase),
            overview: map['overview'] as String?,
            rating: (map['vote_average'] as num?)?.toDouble(),
            popularity: popularity,
            score: score,
          ),
        );
      }
    }
    results.sort((a, b) => b.score.compareTo(a.score));
    return results;
  }

  /// Full metadata lookup for one candidate, merged into [base].
  @override
  Future<MediaItem> applyCandidate(
    MediaItem base,
    MetadataCandidate candidate, {
    double? confidence,
    bool locked = false,
  }) async {
    final imageBase = await _imageBaseUrl();
    if (candidate.isMovie) {
      final detail = await _getLocalized(
        '/movie/${candidate.id}',
        const {'append_to_response': 'credits'},
      );
      if (detail == null) {
        throw const MetadataException('无法读取影片详情');
      }
      return _buildMovieItem(
        base: base,
        candidate: candidate,
        detail: detail,
        imageBase: imageBase,
        confidence: confidence,
        locked: locked,
      );
    }

    final detail = await _getLocalized(
      '/tv/${candidate.id}',
      const {'append_to_response': 'credits'},
    );
    if (detail == null) {
      throw const MetadataException('无法读取剧集详情');
    }
    final item = _buildTvItem(
      base: base,
      candidate: candidate,
      detail: detail,
      imageBase: imageBase,
      confidence: confidence,
      locked: locked,
    );
    return applyEpisodeDetails(item);
  }

  MediaItem _buildMovieItem({
    required MediaItem base,
    required MetadataCandidate candidate,
    required Map<String, dynamic> detail,
    required String imageBase,
    double? confidence,
    bool locked = false,
  }) {
    return MediaItem(
      id: base.id,
      sourceId: base.sourceId,
      remotePath: base.remotePath,
      fileName: base.fileName,
      extension: base.extension,
      fileSize: base.fileSize,
      mediaType: MediaType.movie,
      title: _str(detail['title']) ?? candidate.title,
      seriesName: null,
      originalTitle: _str(detail['original_title']),
      year: _yearOf(detail['release_date']) ?? candidate.year,
      seasonNumber: null,
      episodeNumber: null,
      episodeEndNumber: null,
      tmdbId: candidate.id,
      tmdbKind: 'movie',
      metadataSource: MetadataProvider.tmdb.id,
      metadataSourceId: '${candidate.id}',
      overview: _str(detail['overview']) ?? candidate.overview,
      tagline: _str(detail['tagline']),
      posterUrl: _image(detail['poster_path'], 'w500', imageBase) ??
          candidate.posterUrl,
      backdropUrl:
          _image(detail['backdrop_path'], 'w1280', imageBase) ??
              candidate.backdropUrl,
      episodeStillUrl: null,
      seasonPosterUrl: null,
      rating: _double(detail['vote_average']) ?? candidate.rating,
      genres: _genres(detail['genres']),
      castNames: _cast(detail['credits']),
      country: _countries(detail['production_countries']),
      runtimeMinutes: _int(detail['runtime']),
      totalEpisodes: null,
      airStatus: null,
      matchConfidence: confidence,
      matchLocked: locked,
      scraped: true,
      subtitles: base.subtitles,
      positionMs: base.positionMs,
      durationMs: base.durationMs,
      lastWatchedAt: base.lastWatchedAt,
      updatedAt: DateTime.now(),
    );
  }

  MediaItem _buildTvItem({
    required MediaItem base,
    required MetadataCandidate candidate,
    required Map<String, dynamic> detail,
    required String imageBase,
    double? confidence,
    bool locked = false,
  }) {
    return MediaItem(
      id: base.id,
      sourceId: base.sourceId,
      remotePath: base.remotePath,
      fileName: base.fileName,
      extension: base.extension,
      fileSize: base.fileSize,
      mediaType: MediaType.tvEpisode,
      title: _str(detail['name']) ?? candidate.title,
      seriesName: _str(detail['name']) ?? candidate.title,
      originalTitle: _str(detail['original_name']),
      year: _yearOf(detail['first_air_date']) ?? candidate.year,
      seasonNumber: base.seasonNumber ?? 1,
      episodeNumber: base.episodeNumber ?? 1,
      episodeEndNumber: base.episodeEndNumber,
      tmdbId: candidate.id,
      tmdbKind: 'tv',
      metadataSource: MetadataProvider.tmdb.id,
      metadataSourceId: '${candidate.id}',
      overview: _str(detail['overview']) ?? candidate.overview,
      tagline: _str(detail['tagline']),
      posterUrl: _image(detail['poster_path'], 'w500', imageBase) ??
          candidate.posterUrl,
      backdropUrl:
          _image(detail['backdrop_path'], 'w1280', imageBase) ??
              candidate.backdropUrl,
      episodeStillUrl: null,
      seasonPosterUrl:
          _seasonPoster(detail, base.seasonNumber ?? 1, imageBase),
      rating: _double(detail['vote_average']) ?? candidate.rating,
      genres: _genres(detail['genres']),
      castNames: _cast(detail['credits']),
      country: _countries(detail['origin_country']),
      runtimeMinutes: _firstRuntime(detail['episode_run_time']),
      totalEpisodes: _int(detail['number_of_episodes']),
      airStatus: _str(detail['status']),
      matchConfidence: confidence,
      matchLocked: locked,
      scraped: true,
      subtitles: base.subtitles,
      positionMs: base.positionMs,
      durationMs: base.durationMs,
      lastWatchedAt: base.lastWatchedAt,
      updatedAt: DateTime.now(),
    );
  }

  /// Fills in per-episode title, synopsis and still image.
  Future<MediaItem> applyEpisodeDetails(MediaItem item) async {
    if (item.tmdbId == null || item.tmdbKind != 'tv') return item;
    final season = item.seasonNumber ?? 1;
    final episode = item.episodeNumber ?? 1;
    final data = await _getLocalized(
      '/tv/${item.tmdbId}/season/$season/episode/$episode',
      const {},
    );
    if (data == null) return item;
    final name = _str(data['name']);
    final overview = _str(data['overview']);
    final still = _image(data['still_path'], 'w300', await _imageBaseUrl());
    return MediaItem(
      id: item.id,
      sourceId: item.sourceId,
      remotePath: item.remotePath,
      fileName: item.fileName,
      extension: item.extension,
      fileSize: item.fileSize,
      mediaType: item.mediaType,
      title: name ?? item.title,
      seriesName: item.seriesName,
      originalTitle: item.originalTitle,
      year: item.year,
      seasonNumber: item.seasonNumber,
      episodeNumber: item.episodeNumber,
      episodeEndNumber: item.episodeEndNumber,
      tmdbId: item.tmdbId,
      tmdbKind: item.tmdbKind,
      metadataSource: item.metadataSource,
      metadataSourceId: item.metadataSourceId,
      overview: overview ?? item.overview,
      tagline: item.tagline,
      posterUrl: item.posterUrl,
      backdropUrl: item.backdropUrl,
      episodeStillUrl: still ?? item.episodeStillUrl,
      seasonPosterUrl: item.seasonPosterUrl,
      rating: item.rating,
      genres: item.genres,
      castNames: item.castNames,
      country: item.country,
      runtimeMinutes: item.runtimeMinutes,
      totalEpisodes: item.totalEpisodes,
      airStatus: item.airStatus,
      matchConfidence: item.matchConfidence,
      matchLocked: item.matchLocked,
      scraped: item.scraped,
      subtitles: item.subtitles,
      positionMs: item.positionMs,
      durationMs: item.durationMs,
      lastWatchedAt: item.lastWatchedAt,
      updatedAt: item.updatedAt,
    );
  }

  /// Runs the whole match pipeline for one file.
  @override
  Future<ScrapeResult> scrape({
    required MediaItem base,
    required ParsedMediaName parsed,
    dynamic nfo,
  }) async {
    final nfoMeta = nfo is NfoMetadata ? nfo : null;
    final nfoTitle = nfoMeta?.searchTitle;
    final query = (nfoTitle != null && nfoTitle.isNotEmpty)
        ? nfoTitle
        : parsed.queryTitle;

    final kind = parsed.isSeries ? 'tv' : 'movie';
    final year = nfoMeta?.year ?? parsed.year;

    final candidates = await searchCandidates(
      query: query,
      kind: kind,
      year: year,
    );
    if (candidates.isEmpty) {
      return ScrapeResult(item: base, reason: 'TMDB 未搜索到「$query」');
    }

    final best = candidates.first;
    if (best.score < 0.6) {
      return ScrapeResult(
        item: base,
        candidate: best,
        candidates: candidates,
        reason: '最接近的是《${best.title}》，相似度不足需手动确认',
      );
    }

    final item = await applyCandidate(base, best, confidence: best.score);
    return ScrapeResult(
      item: item,
      candidate: best,
      candidates: candidates,
    );
  }

  // --- helpers ---

  String? _image(Object? path, String size, String imageBase) {
    if (path is! String || path.isEmpty) return null;
    return '$imageBase/$size$path';
  }

  String? _str(Object? value) {
    if (value is String && value.trim().isNotEmpty) return value.trim();
    return null;
  }

  int? _int(Object? value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  double? _double(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  int? _yearOf(Object? date) {
    if (date is! String || date.length < 4) return null;
    return int.tryParse(date.substring(0, 4));
  }

  List<String> _genres(Object? raw) {
    if (raw is! List) return const [];
    final names = <String>[];
    for (final entry in raw) {
      if (entry is Map) {
        final name = entry['name'];
        if (name is String && name.isNotEmpty) names.add(name);
      }
    }
    return names;
  }

  List<String> _cast(Object? credits) {
    if (credits is! Map) return const [];
    final cast = credits['cast'];
    if (cast is! List) return const [];
    final names = <String>[];
    for (final entry in cast) {
      if (entry is Map) {
        final name = entry['name'];
        if (name is String && name.isNotEmpty) names.add(name);
        if (names.length >= 6) break;
      }
    }
    return names;
  }

  String? _countries(Object? raw) {
    if (raw is! List || raw.isEmpty) return null;
    final names = <String>[];
    for (final entry in raw) {
      if (entry is Map) {
        final name = entry['name'] ?? entry['iso_3166_1'];
        if (name is String && name.isNotEmpty) names.add(name);
      } else if (entry is String && entry.isNotEmpty) {
        names.add(entry);
      }
    }
    return names.isEmpty ? null : names.join(' / ');
  }

  int? _firstRuntime(Object? raw) {
    if (raw is! List || raw.isEmpty) return null;
    final first = raw.first;
    if (first is num) return first.toInt();
    return null;
  }

  String? _seasonPoster(
    Map<String, dynamic> detail,
    int season,
    String imageBase,
  ) {
    final seasons = detail['seasons'];
    if (seasons is! List) return null;
    for (final entry in seasons) {
      if (entry is Map) {
        final number = (entry['season_number'] as num?)?.toInt();
        if (number == season) {
          return _image(entry['poster_path'], 'w500', imageBase);
        }
      }
    }
    return null;
  }
}

class SyncFailure {
  const SyncFailure({required this.fileName, required this.reason});

  final String fileName;
  final String reason;
}

class SyncReport {
  const SyncReport({
    this.sourceName = '',
    this.total = 0,
    this.matched = 0,
    this.skipped = 0,
    this.failed = 0,
    this.removed = 0,
    this.failures = const [],
    this.elapsed = Duration.zero,
    this.apiKeyMissing = false,
    this.tmdbSkipped = false,
  });

  final String sourceName;
  final int total;
  final int matched;
  final int skipped;
  final int failed;
  final int removed;
  final List<SyncFailure> failures;
  final Duration elapsed;
  final bool apiKeyMissing;

  /// True when TMDB was wanted but skipped because no API key is saved, so
  /// the scan fell back to Bangumi only.
  final bool tmdbSkipped;

  String get summary {
    if (total == 0) return '$sourceName：没有找到视频文件';
    final parts = <String>[
      '共 $total 个文件',
      '新刮削 $matched',
      '已匹配跳过 $skipped',
      if (failed > 0) '未匹配 $failed',
      if (removed > 0) '清理失效 $removed',
      '${elapsed.inSeconds}s',
    ];
    return '$sourceName：${parts.join(' · ')}';
  }

  SyncReport merge(SyncReport other) {
    return SyncReport(
      sourceName: other.sourceName.isEmpty ? sourceName : other.sourceName,
      total: total + other.total,
      matched: matched + other.matched,
      skipped: skipped + other.skipped,
      failed: failed + other.failed,
      removed: removed + other.removed,
      failures: [...failures, ...other.failures],
      elapsed: elapsed + other.elapsed,
      apiKeyMissing: apiKeyMissing || other.apiKeyMissing,
      tmdbSkipped: tmdbSkipped || other.tmdbSkipped,
    );
  }
}

class LibrarySyncService {
  LibrarySyncService({
    required this.db,
    required this.tmdb,
    required this.bangumi,
  });

  final DatabaseService db;
  final TmdbService tmdb;
  final BangumiService bangumi;
  final _uuid = const Uuid();

  /// Resolves the provider instance for an enum value.
  MetadataSource _sourceFor(MetadataProvider provider) {
    switch (provider) {
      case MetadataProvider.bangumi:
        return bangumi;
      case MetadataProvider.tmdb:
        return tmdb;
    }
  }

  Future<SyncReport> syncSource(
    WebDavSource source, {
    void Function(String status)? onProgress,
    bool forceRefresh = false,
  }) async {
    final stopwatch = Stopwatch()..start();
    final password = await db.getSourcePassword(source.id);
    final client = WebDavClient(source: source, password: password);
    final mode = await db.getScrapeSourceMode();
    final tmdbKey = await db.getTmdbApiKey();
    final failures = <SyncFailure>[];
    var matched = 0;
    var skipped = 0;
    var failed = 0;
    var removed = 0;

    try {
      onProgress?.call('正在扫描 ${source.name} 目录...');
      final discovered = await client.scanVideosRecursively();
      final existing = <String, MediaItem>{};
      for (final item in await db.getMediaItemsForSource(source.id)) {
        existing[item.id] = item;
      }

      final items = <MediaItem>[];
      final keepIds = <String>{};

      for (var i = 0; i < discovered.length; i++) {
        final d = discovered[i];
        final id = _uuid.v5(Namespace.url.value, '${source.id}:${d.video.path}');
        keepIds.add(id);
        final parentFolder = _parentFolder(d.video.path);
        var parsed = MediaNameParser.parse(
          d.video.name,
          parentFolderName: parentFolder,
          grandParentFolderName: _grandParentFolder(d.video.path),
        );
        final old = existing[id];

        // A manual match is never touched by a rescan.
        if (old != null && old.matchLocked) {
          items.add(
            old.copyWith(
              fileSize: d.video.size,
              subtitles: d.subtitles,
              updatedAt: DateTime.now(),
            ),
          );
          skipped++;
          continue;
        }

        // Already matched with decent confidence: keep metadata, skip network.
        if (!forceRefresh &&
            old != null &&
            old.scraped &&
            (old.matchConfidence ?? 0) >= 0.6) {
          items.add(
            old.copyWith(
              fileSize: d.video.size,
              subtitles: d.subtitles,
              updatedAt: DateTime.now(),
            ),
          );
          skipped++;
          continue;
        }

        onProgress?.call(
          '刮削 (${i + 1}/${discovered.length}): ${parsed.queryTitle}',
        );

        NfoMetadata? nfo;
        if (d.nfoPath != null) {
          try {
            nfo = NfoMetadata.parse(await client.fetchTextFile(d.nfoPath!));
          } catch (_) {
            nfo = null;
          }
        }

        if (nfo != null) {
          parsed = ParsedMediaName(
            queryTitle: parsed.queryTitle,
            mediaType: (nfo.season != null || parsed.isSeries)
                ? MediaType.tvEpisode
                : MediaType.movie,
            year: nfo.year ?? parsed.year,
            seasonNumber: nfo.season ?? parsed.seasonNumber,
            episodeNumber: nfo.episode ?? parsed.episodeNumber,
            episodeEndNumber: parsed.episodeEndNumber,
          );
        }

        final base = MediaItem(
          id: id,
          sourceId: source.id,
          remotePath: d.video.path,
          fileName: d.video.name,
          extension: d.video.extension,
          fileSize: d.video.size,
          mediaType: parsed.mediaType,
          title: nfo?.title ?? parsed.queryTitle,
          seriesName:
              nfo?.showTitle ?? (parsed.isSeries ? parsed.queryTitle : null),
          year: parsed.year,
          seasonNumber: parsed.seasonNumber,
          episodeNumber: parsed.episodeNumber,
          episodeEndNumber: parsed.episodeEndNumber,
          subtitles: d.subtitles,
          updatedAt: DateTime.now(),
        );

        // Work out which providers to try, in order, for this file. When no
        // TMDB key is saved the order falls back to Bangumi so a missing key
        // never leaves the library without any metadata at all.
        final usable = ScrapeRouter.effectiveOrder(
          mode: mode,
          title: parsed.queryTitle,
          fileName: d.video.name,
          tmdbKeyConfigured: tmdbKey.isNotEmpty,
        );

        if (usable.isEmpty) {
          items.add(base);
          failed++;
          continue;
        }

        ScrapeResult? result;
        final reasons = <String>[];
        for (final provider in usable) {
          final svc = _sourceFor(provider);
          try {
            final attempt = await svc.scrape(
              base: base,
              parsed: parsed,
              nfo: nfo,
            );
            if (attempt.matched) {
              result = attempt;
              break;
            }
            reasons.add(attempt.reason ?? '${provider.label} 未匹配');
          } on MetadataException catch (e) {
            reasons.add(e.message);
          } catch (e) {
            reasons.add('${provider.label}: $e');
          }
        }

        if (result != null) {
          items.add(result.item);
          matched++;
        } else {
          items.add(base);
          failed++;
          failures.add(
            SyncFailure(
              fileName: d.video.name,
              reason: reasons.isEmpty ? '未能匹配' : reasons.join('；'),
            ),
          );
        }
      }

      await db.upsertMediaItems(items);
      removed = await db.deleteMediaItemsNotIn(source.id, keepIds);
      await db.pruneScrapeCache();
      stopwatch.stop();

      return SyncReport(
        sourceName: source.name,
        total: discovered.length,
        matched: matched,
        skipped: skipped,
        failed: failed,
        removed: removed,
        failures: failures,
        elapsed: stopwatch.elapsed,
        apiKeyMissing: mode == ScrapeSourceMode.tmdbOnly && tmdbKey.isEmpty,
        tmdbSkipped: tmdbKey.isEmpty && mode != ScrapeSourceMode.bangumiOnly,
      );
    } finally {
      client.close();
    }
  }

  String? _parentFolder(String path) {
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.length < 2) return null;
    return segments[segments.length - 2];
  }

  String? _grandParentFolder(String path) {
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.length < 3) return null;
    return segments[segments.length - 3];
  }
}
