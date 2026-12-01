import '../../models/media_item.dart';

class ParsedMediaName {
  const ParsedMediaName({
    required this.queryTitle,
    required this.mediaType,
    this.year,
    this.seasonNumber,
    this.episodeNumber,
  });

  final String queryTitle;
  final MediaType mediaType;
  final int? year;
  final int? seasonNumber;
  final int? episodeNumber;
}

class MediaNameParser {
  MediaNameParser._();

  static final RegExp _tvRegex = RegExp(
    r'[.\s_\-\[]?[Ss](\d{1,2})[.\s_\-]?[Ee](\d{1,3})|\b(\d{1,2})x(\d{1,3})\b',
  );

  static final RegExp _cnEpisodeRegex = RegExp(
    r'第\s*(\d{1,3})\s*[集话話]',
  );

  static final RegExp _yearRegex = RegExp(r'\b(19\d{2}|20\d{2})\b');

  static final RegExp _noiseRegex = RegExp(
    r'\b(2160p|1080p|720p|480p|4k|uhd|hdr|hdr10|dv|dolby|vision|bluray|bdrip|webrip|web\-dl|webdl|remux|x264|x265|h264|h265|hevc|av1|aac|ac3|dts|ddp5\.1|truehd|atmos|10bit|8bit|proper|repack|amzn|nf|hmax)\b',
    caseSensitive: false,
  );

  static ParsedMediaName parse(String fileName, {String? parentFolderName}) {
    final dotIdx = fileName.lastIndexOf('.');
    final stem = dotIdx > 0 ? fileName.substring(0, dotIdx) : fileName;

    // 1. Check TV pattern SxxExx or 1x02
    final tvMatch = _tvRegex.firstMatch(stem);
    if (tvMatch != null) {
      final seasonStr = tvMatch.group(1) ?? tvMatch.group(3);
      final episodeStr = tvMatch.group(2) ?? tvMatch.group(4);
      var rawTitle = stem.substring(0, tvMatch.start);
      if (rawTitle.trim().isEmpty && parentFolderName != null) {
        rawTitle = parentFolderName;
      }
      final cleaned = _cleanTitle(rawTitle);
      final yearMatch = _yearRegex.firstMatch(cleaned);
      final year = yearMatch != null ? int.tryParse(yearMatch.group(1)!) : null;
      final finalTitle = yearMatch != null
          ? cleaned.substring(0, yearMatch.start).trim()
          : cleaned;

      return ParsedMediaName(
        queryTitle: finalTitle.isNotEmpty ? finalTitle : stem,
        mediaType: MediaType.tvEpisode,
        year: year,
        seasonNumber: int.tryParse(seasonStr ?? '') ?? 1,
        episodeNumber: int.tryParse(episodeStr ?? '') ?? 1,
      );
    }

    // 2. Check Chinese episode format e.g. 第01集
    final cnMatch = _cnEpisodeRegex.firstMatch(stem);
    if (cnMatch != null) {
      var rawTitle = stem.substring(0, cnMatch.start);
      if (rawTitle.trim().isEmpty && parentFolderName != null) {
        rawTitle = parentFolderName;
      }
      return ParsedMediaName(
        queryTitle: _cleanTitle(rawTitle),
        mediaType: MediaType.tvEpisode,
        seasonNumber: 1,
        episodeNumber: int.tryParse(cnMatch.group(1)!) ?? 1,
      );
    }

    // 3. Movie fallback
    final cleaned = _cleanTitle(stem);
    final yearMatch = _yearRegex.firstMatch(cleaned);
    int? year;
    String title = cleaned;
    if (yearMatch != null) {
      year = int.tryParse(yearMatch.group(1)!);
      final beforeYear = cleaned.substring(0, yearMatch.start).trim();
      if (beforeYear.isNotEmpty) {
        title = beforeYear;
      }
    }

    return ParsedMediaName(
      queryTitle: title.isNotEmpty ? title : stem,
      mediaType: MediaType.movie,
      year: year,
    );
  }

  static String _cleanTitle(String raw) {
    var s = raw
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\([^\)]*\)'), ' ')
        .replaceAll('.', ' ')
        .replaceAll('_', ' ');
    final noiseMatch = _noiseRegex.firstMatch(s);
    if (noiseMatch != null && noiseMatch.start > 1) {
      s = s.substring(0, noiseMatch.start);
    }
    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}
