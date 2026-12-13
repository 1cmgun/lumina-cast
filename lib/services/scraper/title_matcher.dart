import 'dart:math' as math;

import 'package:xml/xml.dart';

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

