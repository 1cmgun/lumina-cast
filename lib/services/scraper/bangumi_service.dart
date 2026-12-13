import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../../models/media_item.dart';
import 'media_name_parser.dart';
import 'metadata_source.dart';
import 'title_matcher.dart';

/// Bangumi (bgm.tv) scraper. Free, no API key, reachable from mainland China,
/// and by far the best Chinese coverage for anime and CJK shows.
///
/// API notes:
/// - Search: `POST /v0/search/subjects` with `keyword` + `filter.type`.
/// - Detail: `GET /v0/subjects/{id}` returns name / name_cn / summary / images.
/// - Episodes: `GET /v0/episodes?subject_id={id}&type=0` returns per-episode
///   name / name_cn / sort / airdate.
class BangumiService implements MetadataSource {
  BangumiService({
    http.Client? client,
    String? baseUrl,
  })  : _client = client ?? http.Client(),
        _baseUrl = baseUrl ?? 'https://api.bgm.tv';

  final http.Client _client;
  final String _baseUrl;

  /// Bangumi asks clients to identify themselves. Anonymous agents get 403.
  static const String _userAgent =
      'LuminaCast/1.0.6 (https://github.com/1cmgun/lumina-cast)';

  static const Map<String, String> _headers = {
    'User-Agent': _userAgent,
    'Content-Type': 'application/json',
    'Accept': 'application/json',
  };

  @override
  MetadataProvider get provider => MetadataProvider.bangumi;

  @override
  Future<bool> isConfigured() async => true;

  @override
  Future<bool> validateCredentials(String value) async => true;

  @override
  Future<List<MetadataCandidate>> searchCandidates({
    required String query,
    String? kind,
    int? year,
    bool allowYearFallback = true,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    // Bangumi SubjectType: 1 书籍, 2 动画, 3 音乐, 4 游戏, 6 三次元.
    // Anime lives in type 2; live-action films and TV dramas in type 6.
    final types = <int>[];
    if (kind == 'movie') {
      types.add(6);
    } else if (kind == 'tv') {
      types.addAll([2, 6]);
    } else {
      types.addAll([2, 6]);
    }

    final hits = <_BgSubject>[];
    for (final type in types) {
      hits.addAll(await _search(trimmed, type));
    }

    // Bangumi type 1 = 动画, type 2 = 三次元（含日剧、国产剧、真人电影）。
    // We cannot tell movie from series by type alone, so trust the caller's
    // hint: when searching for a series, every hit is treated as a series.
    final treatAsSeries = kind == 'tv';

    final candidates = <MetadataCandidate>[];
    for (final hit in hits) {
      final score = TitleMatcher.score(
        query: trimmed,
        title: hit.nameCn ?? hit.name,
        originalTitle: hit.name,
        queryYear: year,
        candidateYear: hit.year,
        popularity: math.min(hit.ratingTotal / 100, 20),
      );
      candidates.add(
        MetadataCandidate(
          provider: MetadataProvider.bangumi,
          id: hit.id,
          kind: treatAsSeries ? 'tv' : 'movie',
          title: hit.nameCn ?? hit.name,
          originalTitle: hit.name,
          year: hit.year,
          posterUrl: hit.posterUrl,
          backdropUrl: null,
          overview: hit.summary,
          rating: hit.score,
          popularity: hit.ratingTotal.toDouble(),
          score: score,
        ),
      );
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));
    // De-duplicate by id; the same subject can appear under two types.
    final seen = <int>{};
    final unique = <MetadataCandidate>[];
    for (final c in candidates) {
      if (seen.add(c.id)) unique.add(c);
    }
    return unique;
  }

  Future<List<_BgSubject>> _search(String keyword, int type) async {
    try {
      final resp = await _client
          .post(
            Uri.parse('$_baseUrl/v0/search/subjects'),
            headers: _headers,
            body: jsonEncode({
              'keyword': keyword,
              'filter': {
                'type': [type],
                'nsfw': false,
              },
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return const [];
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map) return const [];
      final data = decoded['data'];
      if (data is! List) return const [];
      return data
          .whereType<Map>()
          .map((e) => _BgSubject.fromJson(e.cast<String, dynamic>()))
          .where((e) => e.id > 0)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<Map<String, dynamic>?> _getSubject(int id) async {
    try {
      final resp = await _client
          .get(Uri.parse('$_baseUrl/v0/subjects/$id'), headers: _headers)
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return null;
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map) return null;
      return decoded.cast<String, dynamic>();
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> _getEpisodes(int subjectId) async {
    final all = <Map<String, dynamic>>[];
    // The API caps `limit` at 200, so long-running shows need paging.
    for (var offset = 0; offset < 1000; offset += 200) {
      final page = await _getEpisodePage(subjectId, offset);
      if (page.isEmpty) break;
      all.addAll(page);
      if (page.length < 200) break;
    }
    return all;
  }

  Future<List<Map<String, dynamic>>> _getEpisodePage(
    int subjectId,
    int offset,
  ) async {
    try {
      final resp = await _client
          .get(
            Uri.parse(
              '$_baseUrl/v0/episodes?subject_id=$subjectId&type=0'
              '&limit=200&offset=$offset',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) return const [];
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map) return const [];
      final data = decoded['data'];
      if (data is! List) return const [];
      return data
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<MediaItem> applyCandidate(
    MediaItem base,
    MetadataCandidate candidate, {
    double? confidence,
    bool locked = false,
  }) async {
    final detail = await _getSubject(candidate.id);
    if (detail == null) {
      throw const MetadataException('无法读取 Bangumi 条目详情');
    }

    final nameCn = _str(detail['name_cn']);
    final name = _str(detail['name']);
    final displayTitle = (nameCn != null && nameCn.isNotEmpty)
        ? nameCn
        : (name ?? candidate.title);
    final summary = _str(detail['summary']);
    final images = detail['images'];
    final poster = images is Map ? _imageOf(images, 'large') : null;
    final rating = detail['rating'];
    final score = rating is Map ? _doubleOf(rating['score']) : null;
    final year = _yearOf(detail['date']) ?? candidate.year;
    final tags = _tagNames(detail['tags']);
    final genres = tags.isEmpty ? <String>[candidate.kind] : tags.take(4).toList();
    final totalEpisodes =
        _intOf(detail['total_episodes']) ?? _intOf(detail['eps']);

    final isSeries = base.mediaType == MediaType.tvEpisode ||
        candidate.kind == 'tv';

    var item = MediaItem(
      id: base.id,
      sourceId: base.sourceId,
      remotePath: base.remotePath,
      fileName: base.fileName,
      extension: base.extension,
      fileSize: base.fileSize,
      mediaType: isSeries ? MediaType.tvEpisode : MediaType.movie,
      title: displayTitle,
      seriesName: isSeries ? displayTitle : null,
      originalTitle: name,
      year: year,
      seasonNumber: isSeries ? (base.seasonNumber ?? 1) : null,
      episodeNumber: isSeries ? (base.episodeNumber ?? 1) : null,
      episodeEndNumber: isSeries ? base.episodeEndNumber : null,
      tmdbId: null,
      tmdbKind: null,
      metadataSource: MetadataProvider.bangumi.id,
      metadataSourceId: '${candidate.id}',
      overview: summary,
      tagline: null,
      posterUrl: poster ?? candidate.posterUrl,
      backdropUrl: null,
      episodeStillUrl: null,
      seasonPosterUrl: null,
      rating: score ?? candidate.rating,
      genres: genres,
      castNames: const [],
      country: _str(detail['country']) ?? '日本',
      runtimeMinutes: null,
      totalEpisodes: totalEpisodes,
      airStatus: _airStatus(detail),
      matchConfidence: confidence,
      matchLocked: locked,
      scraped: true,
      subtitles: base.subtitles,
      positionMs: base.positionMs,
      durationMs: base.durationMs,
      lastWatchedAt: base.lastWatchedAt,
      updatedAt: DateTime.now(),
    );

    if (isSeries) {
      item = await _applyEpisode(item, candidate.id);
    }
    return item;
  }

  /// Fills per-episode Chinese title from the subject's episode list.
  Future<MediaItem> _applyEpisode(MediaItem item, int subjectId) async {
    final season = item.seasonNumber ?? 1;
    final episode = item.episodeNumber ?? 1;
    if (season > 1) return item;
    final episodes = await _getEpisodes(subjectId);
    if (episodes.isEmpty) return item;

    Map<String, dynamic>? hit;
    for (final raw in episodes) {
      // `ep` is the episode number inside the subject; `sort` also counts
      // specials, so it can drift away from the real episode index.
      final ep = raw['ep'];
      final number = ep is num ? ep.toInt() : _intOf(raw['sort']);
      if (number == episode) {
        hit = raw;
        break;
      }
    }
    if (hit == null) return item;

    final epNameCn = _str(hit['name_cn']);
    final epName = _str(hit['name']);
    final title = (epNameCn != null && epNameCn.isNotEmpty)
        ? epNameCn
        : (epName ?? item.title);

    return MediaItem(
      id: item.id,
      sourceId: item.sourceId,
      remotePath: item.remotePath,
      fileName: item.fileName,
      extension: item.extension,
      fileSize: item.fileSize,
      mediaType: item.mediaType,
      title: title,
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
      overview: item.overview,
      tagline: item.tagline,
      posterUrl: item.posterUrl,
      backdropUrl: item.backdropUrl,
      episodeStillUrl: item.episodeStillUrl,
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
      updatedAt: DateTime.now(),
    );
  }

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
      return ScrapeResult(item: base, reason: 'Bangumi 未搜索到「$query」');
    }

    final best = candidates.first;
    if (best.score < 0.55) {
      return ScrapeResult(
        item: base,
        candidate: best,
        candidates: candidates,
        reason: 'Bangumi 最接近的是《${best.title}》，相似度不足需手动确认',
      );
    }

    final item = await applyCandidate(base, best, confidence: best.score);
    return ScrapeResult(item: item, candidate: best, candidates: candidates);
  }

  void close() => _client.close();

  // --- helpers ---

  String? _airStatus(Map<String, dynamic> detail) {
    final date = _str(detail['date']);
    final eps = _intOf(detail['eps']);
    if (date == null) return null;
    final parsed = DateTime.tryParse(date);
    if (parsed == null) return null;
    if (parsed.isAfter(DateTime.now())) return '未播出';
    if (eps != null && eps > 0) return '已完结';
    return '连载中';
  }

  List<String> _tagNames(Object? raw) {
    if (raw is! List) return const [];
    final names = <String>[];
    for (final entry in raw) {
      if (entry is Map) {
        final name = _str(entry['name']);
        if (name != null) names.add(name);
      }
    }
    return names;
  }

  String? _imageOf(Map<dynamic, dynamic> images, String key) {
    final value = images[key];
    if (value is String && value.isNotEmpty) {
      return value.replaceFirst('http://', 'https://');
    }
    return null;
  }

  String? _str(Object? value) {
    if (value is String && value.trim().isNotEmpty) return value.trim();
    return null;
  }

  int? _intOf(Object? value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  double? _doubleOf(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  int? _yearOf(Object? date) {
    if (date is! String || date.length < 4) return null;
    return int.tryParse(date.substring(0, 4));
  }
}

/// One Bangumi search / detail payload, reduced to what we need.
class _BgSubject {
  _BgSubject({
    required this.id,
    required this.name,
    this.nameCn,
    this.year,
    this.posterUrl,
    this.summary,
    this.score,
    this.ratingTotal = 0,
    this.type = 2,
  });

  final int id;
  final String name;
  final String? nameCn;
  final int? year;
  final String? posterUrl;
  final String? summary;
  final double? score;
  final int ratingTotal;
  final int type;

  factory _BgSubject.fromJson(Map<String, dynamic> json) {
    final images = json['images'];
    String? poster;
    if (images is Map) {
      final large = images['large'] ?? images['common'] ?? images['medium'];
      if (large is String && large.isNotEmpty) {
        poster = large.replaceFirst('http://', 'https://');
      }
    }
    // Search returns full Subject objects: `rating` is an object with
    // `score` / `total`, while older/slim payloads expose a bare `score`.
    final rating = json['rating'];
    double? score;
    int total = 0;
    if (rating is Map) {
      final s = rating['score'];
      if (s is num) score = s.toDouble();
      final t = rating['total'];
      if (t is num) total = t.toInt();
    } else {
      final s = json['score'];
      if (s is num) score = s.toDouble();
      final t = json['collection_total'];
      if (t is num) total = t.toInt();
    }
    final date = json['date'];
    int? year;
    if (date is String && date.length >= 4) {
      year = int.tryParse(date.substring(0, 4));
    }
    final typeRaw = json['type'];
    final type = typeRaw is num ? typeRaw.toInt() : 6;

    // `summary` on the detail payload, `short_summary` on slim search hits.
    final summary = (json['summary'] as String?)?.trim() ??
        (json['short_summary'] as String?)?.trim();

    return _BgSubject(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String?)?.trim() ?? '',
      nameCn: (json['name_cn'] as String?)?.trim(),
      year: year,
      posterUrl: poster,
      summary: summary,
      score: score,
      ratingTotal: total,
      type: type,
    );
  }
}
