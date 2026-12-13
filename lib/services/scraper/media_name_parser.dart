import '../../models/media_item.dart';

class ParsedMediaName {
  const ParsedMediaName({
    required this.queryTitle,
    required this.mediaType,
    this.year,
    this.seasonNumber,
    this.episodeNumber,
    this.episodeEndNumber,
  });

  final String queryTitle;
  final MediaType mediaType;
  final int? year;
  final int? seasonNumber;
  final int? episodeNumber;

  /// Set for double-episode files such as `S01E01E02`.
  final int? episodeEndNumber;

  bool get isSeries => mediaType == MediaType.tvEpisode;

  @override
  String toString() {
    return 'ParsedMediaName(title: $queryTitle, type: $mediaType, '
        'year: $year, season: $seasonNumber, episode: $episodeNumber'
        '${episodeEndNumber != null ? ', end: $episodeEndNumber' : ''})';
  }
}

/// Turns scene / Chinese / anime style file names into a search title plus
/// season & episode numbers. Deliberately conservative: a wrong guess is worse
/// than falling back to a movie lookup, because the user can always fix a match
/// by hand afterwards.
class MediaNameParser {
  MediaNameParser._();

  /// `S01E02`, `S01.E02`, `s1e2`, `S01E01E02`, `S01E01-E02`
  static final RegExp _seasonEpisode = RegExp(
    r'[Ss](\d{1,2})[\s._-]*[Ee](\d{1,4})'
    r'(?:[\s._-]*(?:[Ee]|-[Ee]?)[\s._-]*(\d{1,4}))?',
  );

  /// `1x02`
  static final RegExp _nxn = RegExp(r'(?:^|[^\d])(\d{1,2})[xX](\d{1,4})(?!\d)');

  /// `Season 1 Episode 2`, `Season.1.EP02`
  static final RegExp _seasonWord = RegExp(
    r'[Ss]eason[\s._-]*(\d{1,2})[\s._-]*(?:[Ee]pisode|[Ee]p|[Ee])[\s._-]*(\d{1,3})',
  );

  /// `EP01`, `Ep.01`, `ep12`
  static final RegExp _epMarker = RegExp(
    r'(?:^|[\s._\[\(\-])(?:EP|Ep|ep)[\s._-]?(\d{1,3})(?!\d)',
  );

  /// `第08集` / `第8话` / `第 12 期` / `第二集`
  static final RegExp _cnEpisode =
      RegExp(r'第\s*([0-9一二三四五六七八九十]{1,3})\s*[集话話期]');

  /// `第一季` / `第2季`
  static final RegExp _cnSeason = RegExp(r'第\s*([0-9一二三四五六七八九十]{1,3})\s*季');

  /// Anime style ` - 01` / ` - 01v2`
  static final RegExp _animeNumber = RegExp(
    r'[\s._]?-[.\s]*(\d{1,4})(?:v\d)?(?:[\s._\[]|$)',
  );

  /// Leading `[01]` bracket numbering.
  static final RegExp _bracketNumber = RegExp(r'^\[(\d{1,3})(?:v\d)?\]');

  /// A file name that is nothing but an episode number, e.g. `05.mkv`.
  static final RegExp _bareNumber = RegExp(r'^(\d{1,4})$');

  static final RegExp _yearRegex =
      RegExp(r'(?:^|[^\d])(19\d{2}|20\d{2})(?![\d])');

  static final RegExp _seasonInFolder = RegExp(
    r'(?:[Ss]eason[\s._-]*(\d{1,2}))|(?:^|[^\w])[Ss](\d{1,2})(?:$|[^\d])',
  );

  static final RegExp _noiseRegex = RegExp(
    r'\b(2160p|1080p|1080i|720p|576p|480p|4k|uhd|hdr10\+?|hdr|dv|dovi|dolby|vision|'
    r'bluray|blu-ray|bdrip|brrip|dvdrip|webrip|web-dl|webdl|web|remux|hdtv|'
    r'x264|x265|h264|h265|hevc|avc|av1|10bit|8bit|'
    r'aac|ac3|eac3|dts|dts-hd|ddp5\.1|dd5\.1|truehd|atmos|flac|'
    r'proper|repack|extended|uncut|imax|amzn|nf|hmax|dsnp|atvp)\b',
    caseSensitive: false,
  );

  static final RegExp _cnNoiseRegex = RegExp(
    '(国语|粤语|粤語|国配|中字|中英|双语|雙語|中文字幕|简繁|繁简|简体|繁体|'
    '合集|完结|全集|全\\d+集|导演剪辑版|未删减|加长版|高清|蓝光|重制版|修复版|'
    '内嵌|外挂|无水印|抢先版|枪版|抢先|TC版|HDTV|DVDRip|'
    '第[0-9一二三四五六七八九十]{1,3}季)',
  );

  static ParsedMediaName parse(
    String fileName, {
    String? parentFolderName,
    String? grandParentFolderName,
  }) {
    final dotIdx = fileName.lastIndexOf('.');
    final stem = dotIdx > 0 ? fileName.substring(0, dotIdx) : fileName;
    final folderSeason = _seasonFromFolder(parentFolderName);

    // `Show/Season 2/05.mkv` — the useful title lives one level higher.
    final titleFolder = (parentFolderName != null &&
            _isSeasonFolder(parentFolderName) &&
            grandParentFolderName != null &&
            grandParentFolderName.isNotEmpty)
        ? grandParentFolderName
        : parentFolderName;

    // 1. SxxExx (also handles double episodes).
    final se = _seasonEpisode.firstMatch(stem);
    if (se != null) {
      return _buildEpisode(
        stem: stem,
        matchStart: se.start,
        season: int.tryParse(se.group(1) ?? ''),
        episode: int.tryParse(se.group(2) ?? ''),
        episodeEnd: int.tryParse(se.group(3) ?? ''),
        parentFolderName: titleFolder,
        folderSeason: folderSeason,
      );
    }

    // 2. 1x02
    final nx = _nxn.firstMatch(stem);
    if (nx != null) {
      return _buildEpisode(
        stem: stem,
        matchStart: nx.start,
        season: int.tryParse(nx.group(1) ?? ''),
        episode: int.tryParse(nx.group(2) ?? ''),
        episodeEnd: null,
        parentFolderName: titleFolder,
        folderSeason: folderSeason,
      );
    }

    // 3. Season 1 Episode 2
    final sw = _seasonWord.firstMatch(stem);
    if (sw != null) {
      return _buildEpisode(
        stem: stem,
        matchStart: sw.start,
        season: int.tryParse(sw.group(1) ?? ''),
        episode: int.tryParse(sw.group(2) ?? ''),
        episodeEnd: null,
        parentFolderName: titleFolder,
        folderSeason: folderSeason,
      );
    }

    // 4. 第N集 / 第N话
    final cn = _cnEpisode.firstMatch(stem);
    if (cn != null) {
      final seasonFromName = _cnSeason.firstMatch(stem);
      final season =
          seasonFromName != null ? _cnNumeral(seasonFromName.group(1)) : null;
      return _buildEpisode(
        stem: stem,
        matchStart: cn.start,
        season: season ?? folderSeason,
        episode: _cnNumeral(cn.group(1)),
        episodeEnd: null,
        parentFolderName: titleFolder,
        folderSeason: folderSeason,
        seasonExplicit: season != null,
      );
    }

    // 5. EP01
    final ep = _epMarker.firstMatch(stem);
    if (ep != null) {
      return _buildEpisode(
        stem: stem,
        matchStart: ep.start,
        season: folderSeason,
        episode: int.tryParse(ep.group(1) ?? ''),
        episodeEnd: null,
        parentFolderName: titleFolder,
        folderSeason: folderSeason,
      );
    }

    // 6. Anime style ` - 01`, only when the number cannot be a year.
    final anime = _animeNumber.firstMatch(stem);
    if (anime != null) {
      final value = int.tryParse(anime.group(1) ?? '');
      final looksLikeYear = value != null && value >= 1900 && value <= 2099;
      if (value != null && !looksLikeYear) {
        return _buildEpisode(
          stem: stem,
          matchStart: anime.start,
          season: folderSeason,
          episode: value,
          episodeEnd: null,
          parentFolderName: titleFolder,
          folderSeason: folderSeason,
        );
      }
    }

    // 7. Leading `[01]`
    final bracket = _bracketNumber.firstMatch(stem);
    if (bracket != null) {
      return _buildEpisode(
        stem: stem,
        matchStart: bracket.start,
        season: folderSeason,
        episode: int.tryParse(bracket.group(1) ?? ''),
        episodeEnd: null,
        parentFolderName: titleFolder,
        folderSeason: folderSeason,
      );
    }

    // 8. Bare episode number inside a series folder: `05.mkv`, `12.mp4`.
    final bare = _bareNumber.firstMatch(stem.trim());
    if (bare != null && parentFolderName != null && parentFolderName.isNotEmpty) {
      final value = int.tryParse(bare.group(1) ?? '');
      final folderHasYear = _yearRegex.hasMatch(parentFolderName);
      if (value != null && value <= 999 && !folderHasYear) {
        return _buildEpisode(
          stem: stem,
          matchStart: 0,
          season: folderSeason,
          episode: value,
          episodeEnd: null,
          parentFolderName: titleFolder,
          folderSeason: folderSeason,
        );
      }
    }

    // 9. Movie fallback.
    final cleaned = _cleanTitle(stem);
    final yearMatch = _yearRegex.firstMatch(cleaned);
    int? year;
    String title = cleaned;
    if (yearMatch != null) {
      year = int.tryParse(yearMatch.group(1)!);
      final beforeYear = cleaned.substring(0, yearMatch.start).trim();
      if (beforeYear.isNotEmpty) title = beforeYear;
    }
    if (title.isEmpty) title = cleaned;
    return ParsedMediaName(
      queryTitle: title.isNotEmpty ? title : stem,
      mediaType: MediaType.movie,
      year: year,
    );
  }

  static ParsedMediaName _buildEpisode({
    required String stem,
    required int matchStart,
    required int? season,
    required int? episode,
    required int? episodeEnd,
    required String? parentFolderName,
    required int? folderSeason,
    bool seasonExplicit = true,
  }) {
    var rawTitle = matchStart > 0 ? stem.substring(0, matchStart) : '';
    if (rawTitle.trim().isEmpty && parentFolderName != null) {
      rawTitle = parentFolderName;
    }
    var cleaned = _cleanTitle(rawTitle);
    if (cleaned.isEmpty) cleaned = _cleanTitle(stem);

    final yearMatch = _yearRegex.firstMatch(cleaned);
    int? year;
    if (yearMatch != null) {
      year = int.tryParse(yearMatch.group(1)!);
      final beforeYear = cleaned.substring(0, yearMatch.start).trim();
      if (beforeYear.isNotEmpty) cleaned = beforeYear;
    }

    final resolvedSeason = (seasonExplicit && season != null)
        ? season
        : (folderSeason ?? season ?? 1);

    return ParsedMediaName(
      queryTitle: cleaned.isNotEmpty ? cleaned : stem,
      mediaType: MediaType.tvEpisode,
      year: year,
      seasonNumber: resolvedSeason,
      episodeNumber: episode ?? 1,
      episodeEndNumber:
          (episodeEnd != null && episodeEnd > (episode ?? 0)) ? episodeEnd : null,
    );
  }

  /// True when a folder carries nothing but a season marker, e.g. `Season 2`.
  static bool _isSeasonFolder(String name) {
    final stripped = name
        .replaceAll(RegExp(r'[Ss]eason[\s._-]*\d{1,2}'), '')
        .replaceAll(RegExp(r'第\s*[0-9一二三四五六七八九十]{1,3}\s*季'), '')
        .replaceAll(RegExp(r'^[Ss]\d{1,2}$'), '')
        .replaceAll(RegExp(r'[\s._\-\[\]\(\)]'), '');
    return stripped.isEmpty;
  }

  static int? _seasonFromFolder(String? folderName) {
    if (folderName == null || folderName.isEmpty) return null;
    final cn = _cnSeason.firstMatch(folderName);
    if (cn != null) return _cnNumeral(cn.group(1));
    final m = _seasonInFolder.firstMatch(folderName);
    if (m != null) {
      final first = m.group(1);
      if (first != null) return int.tryParse(first);
      final second = m.group(2);
      if (second != null) return int.tryParse(second);
    }
    return null;
  }

  static int? _cnNumeral(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final asNumber = int.tryParse(raw);
    if (asNumber != null) return asNumber;
    const map = <String, int>{
      '一': 1,
      '二': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
      '十': 10,
    };
    if (raw == '十') return 10;
    if (raw.length == 2 && raw[0] == '十') {
      final unit = map[raw[1]];
      return unit != null ? 10 + unit : null;
    }
    if (raw.length == 2 && raw[1] == '十') {
      final tens = map[raw[0]];
      return tens != null ? tens * 10 : null;
    }
    if (raw.length == 3 && raw[1] == '十') {
      final tens = map[raw[0]];
      final unit = map[raw[2]];
      if (tens != null && unit != null) return tens * 10 + unit;
    }
    return map[raw];
  }

  static String _cleanTitle(String raw) {
    var s = raw
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\{[^}]*\}'), ' ')
        .replaceAll(RegExp(r'\([^\)]*\)'), ' ')
        .replaceAll(RegExp(r'[._]+'), ' ');

    final noiseMatch = _noiseRegex.firstMatch(s);
    if (noiseMatch != null && noiseMatch.start > 1) {
      s = s.substring(0, noiseMatch.start);
    }
    final cnNoise = _cnNoiseRegex.firstMatch(s);
    if (cnNoise != null && cnNoise.start > 1) {
      s = s.substring(0, cnNoise.start);
    }

    s = s
        .replaceAll(RegExp(r'[\[\]\(\)\{\}]'), ' ')
        .replaceAll(RegExp(r'\s+-\s+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    s = s.replaceAll(RegExp(r'[-–—:;,~\s]+$'), '').trim();
    s = s.replaceAll(RegExp(r'^[-–—:;,~\s]+'), '').trim();
    return s;
  }
}
