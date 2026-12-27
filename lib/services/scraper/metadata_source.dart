import '../../models/media_item.dart';
import 'media_name_parser.dart';

/// Which metadata provider produced a candidate.
enum MetadataProvider {
  tmdb,
  bangumi,
}

extension MetadataProviderLabel on MetadataProvider {
  String get label {
    switch (this) {
      case MetadataProvider.tmdb:
        return 'TMDB';
      case MetadataProvider.bangumi:
        return 'Bangumi';
    }
  }

  /// Stable string used in the database and in settings storage.
  String get id => name;

  static MetadataProvider fromId(String? id) {
    switch (id) {
      case 'bangumi':
        return MetadataProvider.bangumi;
      case 'tmdb':
      default:
        return MetadataProvider.tmdb;
    }
  }
}

/// User-facing scraping strategy.
enum ScrapeSourceMode {
  /// Route by file name: anime / CJK titles to Bangumi, everything else to
  /// TMDB, falling back to the other provider when the first one misses.
  auto,
  tmdbOnly,
  bangumiOnly,
}

extension ScrapeSourceModeLabel on ScrapeSourceMode {
  String get label {
    switch (this) {
      case ScrapeSourceMode.auto:
        return '自动（推荐）';
      case ScrapeSourceMode.tmdbOnly:
        return '仅 TMDB';
      case ScrapeSourceMode.bangumiOnly:
        return '仅 Bangumi';
    }
  }

  String get description {
    switch (this) {
      case ScrapeSourceMode.auto:
        return '番剧与国产剧走 Bangumi，电影与欧美剧走 TMDB，首个源没匹配到会自动换另一个';
      case ScrapeSourceMode.tmdbOnly:
        return '只查 TMDB，需要 API Key，国内网络可能不稳定';
      case ScrapeSourceMode.bangumiOnly:
        return '只查 Bangumi 番组计划，无需 Key，ACG 与日番中文数据最全';
    }
  }

  String get id => name;

  static ScrapeSourceMode fromId(String? id) {
    switch (id) {
      case 'tmdbOnly':
        return ScrapeSourceMode.tmdbOnly;
      case 'bangumiOnly':
        return ScrapeSourceMode.bangumiOnly;
      case 'auto':
      default:
        return ScrapeSourceMode.auto;
    }
  }
}

/// One search hit, normalized across providers.
class MetadataCandidate {
  MetadataCandidate({
    required this.provider,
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

  final MetadataProvider provider;
  final int id;

  /// 'movie' or 'tv'.
  final String kind;
  final String title;
  final String? originalTitle;
  final int? year;
  final String? posterUrl;
  final String? backdropUrl;
  final String? overview;

  /// Provider-native score; TMDB is 0..10, Bangumi 0..10 as well.
  final double? rating;
  final double popularity;

  /// 0..1 confidence of this hit for the query that produced it.
  double score;

  bool get isMovie => kind == 'movie';

  String get providerLabel => provider.label;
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
  final MetadataCandidate? candidate;
  final List<MetadataCandidate> candidates;
  final String? reason;

  bool get matched => item.scraped;
}

/// Thrown when a provider is misconfigured or rejects the request.
class MetadataException implements Exception {
  const MetadataException(this.message, [this.statusCode]);

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Common surface every scraper must implement.
abstract class MetadataSource {
  MetadataProvider get provider;

  /// False when the source cannot be used yet (e.g. missing API key).
  Future<bool> isConfigured();

  /// Verifies user-supplied credentials, if the source needs any.
  Future<bool> validateCredentials(String value);

  /// Scored search hits, best first.
  Future<List<MetadataCandidate>> searchCandidates({
    required String query,
    String? kind,
    int? year,
    bool allowYearFallback = true,
  });

  /// Full metadata merged into [base].
  Future<MediaItem> applyCandidate(
    MediaItem base,
    MetadataCandidate candidate, {
    double? confidence,
    bool locked = false,
  });

  /// Runs the whole pipeline for one file.
  Future<ScrapeResult> scrape({
    required MediaItem base,
    required ParsedMediaName parsed,
    dynamic nfo,
  });
}

/// Decides which provider should handle a given file.
class ScrapeRouter {
  ScrapeRouter._();

  /// Heuristics for "this is probably an anime or a CJK show".
  static bool looksAsian(String title, {String? fileName}) {
    // Any CJK character in the title is a strong signal.
    for (final code in title.codeUnits) {
      if (code >= 0x3040 && code <= 0x30ff) return true; // kana
      if (code >= 0x4e00 && code <= 0x9fff) return true; // han
    }
    if (fileName == null) return false;

    // Fansub-specific markers. Deliberately excludes generic codec tags such
    // as x264 / HEVC / AAC, which western releases use just as often.
    final lower = fileName.toLowerCase();
    const fansubHints = [
      '字幕组',
      '字幕組',
      '简日',
      '繁日',
      '简繁',
      '简繁日',
      'fansub',
      'ma10p',
      '10bit',
      'bdrip',
    ];
    for (final hint in fansubHints) {
      if (lower.contains(hint)) return true;
    }
    return false;
  }

  /// Providers to try, in order, for the given mode and file. The second
  /// provider acts as a fallback when the first one finds nothing.
  static List<MetadataProvider> orderFor({
    required ScrapeSourceMode mode,
    required String title,
    String? fileName,
  }) {
    switch (mode) {
      case ScrapeSourceMode.tmdbOnly:
        return const [MetadataProvider.tmdb];
      case ScrapeSourceMode.bangumiOnly:
        return const [MetadataProvider.bangumi];
      case ScrapeSourceMode.auto:
        // CJK titles and fansub releases almost always live in Bangumi, which
        // has far better Chinese data than TMDB.
        if (looksAsian(title, fileName: fileName)) {
          return const [MetadataProvider.bangumi, MetadataProvider.tmdb];
        }
        return const [MetadataProvider.tmdb, MetadataProvider.bangumi];
    }
  }

  /// Same order as [orderFor], minus providers that cannot run right now.
  ///
  /// TMDB needs an API key; when it is missing the user still wants Bangumi
  /// to work, even in the default "auto" mode (which routes western-looking
  /// filenames to TMDB first) or when they explicitly picked TMDB-only
  /// without a key. Otherwise every file would fail and the library would
  /// stay empty.
  static List<MetadataProvider> effectiveOrder({
    required ScrapeSourceMode mode,
    required String title,
    String? fileName,
    required bool tmdbKeyConfigured,
  }) {
    final order = orderFor(mode: mode, title: title, fileName: fileName);
    if (tmdbKeyConfigured) return order;
    final usable =
        order.where((provider) => provider != MetadataProvider.tmdb).toList();
    // With no TMDB key, Bangumi is the only source that can still produce
    // metadata, whatever mode was selected.
    return usable.isEmpty ? const [MetadataProvider.bangumi] : usable;
  }
}
