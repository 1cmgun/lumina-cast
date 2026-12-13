import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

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

class TmdbException implements Exception {
  const TmdbException(this.message, [this.statusCode]);

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// One TMDB search hit with the confidence it earned against the file name.
class TmdbCandidate {
  TmdbCandidate({
    required this.id,
    required this.kind,
    required this.title,
    this.originalTitle,
    this.year,
    this.posterUrl,
    this.backdropUrl,
    this.overview,
    this.rating,
    this.popularity = 0,
    this.score = 0,
  });

  final int id;

  /// 'movie' or 'tv'.
  final String kind;
  final String title;
  final String? originalTitle;
  final int? year;
  final String? posterUrl;
  final String? backdropUrl;
  final String? overview;
  final double? rating;
  final double popularity;

  /// 0..1 confidence of this hit for the query that produced it.
  double score;

  bool get isMovie => kind == 'movie';
}

/// Fuzzy title matching used to rank TMDB hits. Works for Latin and CJK text
/// because it falls back to character bigrams when word splitting is useless.
class TitleMatcher {
  TitleMatcher._();

  static String normalize(String input) {
    final lower = input.toLowerCase();
    final buffer = StringBuffer();
    for (var i = 0; i < lower.length; i++) {
      final code = lower.codeUnitAt(i);
      final ch = lower[i];
      final isAsciiAlnum =
          (code >= 48 && code <= 57) || (code >= 97 && code <= 122);
      final isCjk = code >= 0x4e00 && code <= 0x9fff;
      if (isAsciiAlnum || isCjk) {
        buffer.write(ch);
      } else {
        buffer.write(' ');
      }
    }
    return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static double similarity(String a, String b) {
    final na = normalize(a);
    final nb = normalize(b);
    if (na.isEmpty || nb.isEmpty) return 0;
    if (na == nb) return 1;
    if (na.length >= 3 && nb.contains(na)) return 0.88;
    if (nb.length >= 3 && na.contains(nb)) return 0.88;

    final dice = _dice(na.replaceAll(' ', ''), nb.replaceAll(' ', ''));
    final tokenScore = _tokenJaccard(na, nb);
    return math.max(dice, tokenScore * 0.95);
  }

  static double _dice(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    if (a == b) return 1;
    if (a.length < 2 || b.length < 2) return 0;
    final aGrams = <String>{};
    for (var i = 0; i < a.length - 1; i++) {
      aGrams.add(a.substring(i, i + 2));
    }
    final bGrams = <String>{};
    for (var i = 0; i < b.length - 1; i++) {
      bGrams.add(b.substring(i, i + 2));
    }
    var intersection = 0;
    for (final gram in aGrams) {
      if (bGrams.contains(gram)) intersection++;
    }
    final total = aGrams.length + bGrams.length;
    if (total == 0) return 0;
    return 2 * intersection / total;
  }

  static double _tokenJaccard(String a, String b) {
    final ta = a.split(' ').where((e) => e.isNotEmpty).toSet();
    final tb = b.split(' ').where((e) => e.isNotEmpty).toSet();
    if (ta.isEmpty || tb.isEmpty) return 0;
    var shared = 0;
    for (final token in ta) {
      if (tb.contains(token)) shared++;
    }
    return shared / math.max(ta.length, tb.length);
  }

  static double score({
    required String query,
    required String title,
    String? originalTitle,
    int? queryYear,
    int? candidateYear,
    double popularity = 0,
  }) {
    var best = similarity(query, title);
    if (originalTitle != null && originalTitle.isNotEmpty) {
      best = math.max(best, similarity(query, originalTitle));
    }

    var result = best;
    if (queryYear != null && candidateYear != null) {
      final diff = (queryYear - candidateYear).abs();
      if (diff == 0) {
        result += 0.18;
      } else if (diff == 1) {
        result += 0.06;
      } else if (diff <= 2) {
        result -= 0.06;
      } else {
        result -= 0.3;
      }
    } else if (queryYear != null && candidateYear == null) {
      result -= 0.04;
    }

    result += math.min(popularity / 2000, 0.05);
    return result.clamp(0.0, 1.5).toDouble();
  }
}

/// Result of trying to match one file.
class ScrapeResult {
  ScrapeResult({
    required this.item,
    this.candidate,
    this.candidates = const [],
    this.reason,
  });

  final MediaItem item;
  final TmdbCandidate? candidate;
  final List<TmdbCandidate> candidates;
  final String? reason;

  bool get matched => item.scraped;
}

/// NFO sidecar metadata. Read before TMDB so hand-curated libraries stay exact.
class NfoMetadata {
  const NfoMetadata({
    this.title,
    this.showTitle,
    this.year,
    this.season,
    this.episode,
    this.tmdbId,
    this.kind,
  });

  final String? title;
  final String? showTitle;
  final int? year;
  final int? season;
  final int? episode;
  final int? tmdbId;
  final String? kind;

  String? get searchTitle {
    if (showTitle != null && showTitle!.trim().isNotEmpty) {
      return showTitle!.trim();
    }
    if (title != null && title!.trim().isNotEmpty) return title!.trim();
    return null;
  }

  static NfoMetadata? parse(String raw) {
    try {
      final doc = XmlDocument.parse(raw);

      String? textOf(String name) {
        final nodes = doc.findAllElements(name);
        if (nodes.isEmpty) return null;
        final value = nodes.first.innerText.trim();
        return value.isEmpty ? null : value;
      }

      int? intOf(String name) {
        final value = textOf(name);
        if (value == null) return null;
        return int.tryParse(value);
      }

      int? tmdbId;
      for (final node in doc.findAllElements('uniqueid')) {
        final type = node.getAttribute('type')?.toLowerCase();
        if (type == 'tmdb') {
          tmdbId = int.tryParse(node.innerText.trim());
        }
      }
      tmdbId ??= intOf('tmdbid');

      return NfoMetadata(
        title: textOf('title'),
        showTitle: textOf('showtitle'),
        year: intOf('year'),
        season: intOf('season'),
        episode: intOf('episode'),
        tmdbId: tmdbId,
        kind: intOf('season') != null ? 'tv' : null,
      );
    } catch (_) {
      return null;
    }
  }
}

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

class TmdbService {
  TmdbService(this._db);

  final DatabaseService _db;
  final http.Client _client = http.Client();
  final _ConcurrencyLimiter _limiter = _ConcurrencyLimiter(4);
  String? _cachedKey;

  Future<String> _apiKey() async {
    if (_cachedKey == null) {
      _cachedKey = await _db.getTmdbApiKey();
    }
    return _cachedKey ?? '';
  }

  void invalidateKey() {
    _cachedKey = null;
  }

  /// Verifies an API key against a cheap endpoint.
  Future<bool> validateKey(String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) return false;
    try {
      final uri = Uri.parse('${AppConstants.tmdbBaseUrl}/configuration')
          .replace(queryParameters: {'api_key': trimmed});
      final resp =
          await _client.get(uri).timeout(const Duration(seconds: 10));
      return resp.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> _get(
    String path,
    Map<String, String> params, {
    bool useCache = true,
  }) async {
    final key = await _apiKey();
    if (key.isEmpty) {
      throw const TmdbException('未配置 TMDB API Key');
    }

    final cacheKey = '$path?${_canonical(params)}';
    if (useCache) {
      final cached = await _db.getScrapeCache(cacheKey);
      if (cached != null) {
        if (cached['__negative'] == true) return null;
        return cached;
      }
    }

    final allParams = <String, String>{'api_key': key};
    allParams.addAll(params);
    final uri = Uri.parse('${AppConstants.tmdbBaseUrl}$path')
        .replace(queryParameters: allParams);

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
          throw const TmdbException('TMDB API Key 无效或已失效', 401);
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
      } on TmdbException {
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

    var results = await _searchEndpoints(
      endpoints: endpoints,
      query: trimmed,
      year: year,
    );

    // A wrong year in the file name must never hide the right title.
    if (results.isEmpty && year != null && allowYearFallback) {
      results = await _searchEndpoints(
        endpoints: endpoints,
        query: trimmed,
        year: null,
      );
    }
    return results;
  }

  Future<List<TmdbCandidate>> _searchEndpoints({
    required List<String> endpoints,
    required String query,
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
      } on TmdbException {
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
          TmdbCandidate(
            id: id,
            kind: isMovie ? 'movie' : 'tv',
            title: title,
            originalTitle: isMovie
                ? map['original_title'] as String?
                : map['original_name'] as String?,
            year: candidateYear,
            posterUrl: _image(map['poster_path'], 'w342'),
            backdropUrl: _image(map['backdrop_path'], 'w780'),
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
  Future<MediaItem> applyCandidate(
    MediaItem base,
    TmdbCandidate candidate, {
    double? confidence,
    bool locked = false,
  }) async {
    if (candidate.isMovie) {
      final detail = await _getLocalized(
        '/movie/${candidate.id}',
        const {'append_to_response': 'credits'},
      );
      if (detail == null) {
        throw const TmdbException('无法读取影片详情');
      }
      return _buildMovieItem(
        base: base,
        candidate: candidate,
        detail: detail,
        confidence: confidence,
        locked: locked,
      );
    }

    final detail = await _getLocalized(
      '/tv/${candidate.id}',
      const {'append_to_response': 'credits'},
    );
    if (detail == null) {
      throw const TmdbException('无法读取剧集详情');
    }
    final item = _buildTvItem(
      base: base,
      candidate: candidate,
      detail: detail,
      confidence: confidence,
      locked: locked,
    );
    return applyEpisodeDetails(item);
  }

  MediaItem _buildMovieItem({
    required MediaItem base,
    required TmdbCandidate candidate,
    required Map<String, dynamic> detail,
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
      overview: _str(detail['overview']) ?? candidate.overview,
      tagline: _str(detail['tagline']),
      posterUrl: _image(detail['poster_path'], 'w500') ?? candidate.posterUrl,
      backdropUrl:
          _image(detail['backdrop_path'], 'w1280') ?? candidate.backdropUrl,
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
    required TmdbCandidate candidate,
    required Map<String, dynamic> detail,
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
      overview: _str(detail['overview']) ?? candidate.overview,
      tagline: _str(detail['tagline']),
      posterUrl: _image(detail['poster_path'], 'w500') ?? candidate.posterUrl,
      backdropUrl:
          _image(detail['backdrop_path'], 'w1280') ?? candidate.backdropUrl,
      episodeStillUrl: null,
      seasonPosterUrl: _seasonPoster(detail, base.seasonNumber ?? 1),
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
    final still = _image(data['still_path'], 'w300');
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
  Future<ScrapeResult> scrape({
    required MediaItem base,
    required ParsedMediaName parsed,
    NfoMetadata? nfo,
  }) async {
    final nfoTitle = nfo?.searchTitle;
    final query = (nfoTitle != null && nfoTitle.isNotEmpty)
        ? nfoTitle
        : parsed.queryTitle;

    final kind = parsed.isSeries ? 'tv' : 'movie';
    final year = nfo?.year ?? parsed.year;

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

  String? _image(Object? path, String size) {
    if (path is! String || path.isEmpty) return null;
    return '${AppConstants.tmdbImageBaseUrl}/$size$path';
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

  String? _seasonPoster(Map<String, dynamic> detail, int season) {
    final seasons = detail['seasons'];
    if (seasons is! List) return null;
    for (final entry in seasons) {
      if (entry is Map) {
        final number = (entry['season_number'] as num?)?.toInt();
        if (number == season) {
          return _image(entry['poster_path'], 'w500');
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
    );
  }
}

class LibrarySyncService {
  LibrarySyncService({
    required this.db,
    required this.tmdb,
  });

  final DatabaseService db;
  final TmdbService tmdb;
  final _uuid = const Uuid();

  Future<SyncReport> syncSource(
    WebDavSource source, {
    void Function(String status)? onProgress,
    bool forceRefresh = false,
  }) async {
    final stopwatch = Stopwatch()..start();
    final password = await db.getSourcePassword(source.id);
    final client = WebDavClient(source: source, password: password);
    final apiKey = await db.getTmdbApiKey();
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

        if (apiKey.isEmpty) {
          items.add(base);
          failed++;
          continue;
        }

        try {
          final result = await tmdb.scrape(
            base: base,
            parsed: parsed,
            nfo: nfo,
          );
          items.add(result.item);
          if (result.item.scraped) {
            matched++;
          } else {
            failed++;
            failures.add(
              SyncFailure(
                fileName: d.video.name,
                reason: result.reason ?? '未能匹配',
              ),
            );
          }
        } on TmdbException catch (e) {
          items.add(base);
          failed++;
          failures.add(SyncFailure(fileName: d.video.name, reason: e.message));
        } catch (e) {
          items.add(base);
          failed++;
          failures.add(SyncFailure(fileName: d.video.name, reason: '$e'));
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
        apiKeyMissing: apiKey.isEmpty,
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
