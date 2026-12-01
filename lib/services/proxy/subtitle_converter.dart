import 'dart:convert';

class SubtitleConverter {
  SubtitleConverter._();

  static String toWebVtt(String rawContent, String extension) {
    final ext = extension.toLowerCase();
    if (ext == 'vtt') return rawContent;
    if (ext == 'srt') return _srtToVtt(rawContent);
    if (ext == 'ass' || ext == 'ssa') return _assToVtt(rawContent);
    return 'WEBVTT\n\n$rawContent';
  }

  static String _srtToVtt(String srt) {
    final normalized = srt.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalized.split('\n');
    final out = StringBuffer('WEBVTT\n\n');
    final timeRegex = RegExp(
      r'(\d{2}:\d{2}:\d{2}),(\d{3})\s*-->\s*(\d{2}:\d{2}:\d{2}),(\d{3})',
    );

    for (final line in lines) {
      final m = timeRegex.firstMatch(line);
      if (m != null) {
        out.writeln(
          '${m.group(1)}.${m.group(2)} --> ${m.group(3)}.${m.group(4)}',
        );
      } else {
        out.writeln(line);
      }
    }
    return out.toString();
  }

  static String _assToVtt(String ass) {
    final normalized = ass.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final out = StringBuffer('WEBVTT\n\n');

    for (final line in const LineSplitter().convert(normalized)) {
      if (!line.startsWith('Dialogue:')) continue;
      final payload = line.substring('Dialogue:'.length).trim();
      // Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
      final parts = payload.split(',');
      if (parts.length < 10) continue;

      final start = _assTimeToVtt(parts[1].trim());
      final end = _assTimeToVtt(parts[2].trim());
      final rawText = parts.sublist(9).join(',');
      final cleanText = rawText
          .replaceAll(RegExp(r'\{[^}]*\}'), '')
          .replaceAll(r'\N', '\n')
          .replaceAll(r'\n', '\n')
          .trim();

      if (cleanText.isNotEmpty) {
        out.writeln('$start --> $end');
        out.writeln(cleanText);
        out.writeln();
      }
    }
    return out.toString();
  }

  static String _assTimeToVtt(String assTime) {
    // ASS format: H:MM:SS.cc -> VTT: HH:MM:SS.cc0
    final parts = assTime.split(':');
    if (parts.length != 3) return '00:00:00.000';
    final h = parts[0].padLeft(2, '0');
    final m = parts[1].padLeft(2, '0');
    final secParts = parts[2].split('.');
    final s = secParts[0].padLeft(2, '0');
    final ms = secParts.length > 1 ? secParts[1].padRight(3, '0') : '000';
    return '$h:$m:$s.$ms';
  }
}
