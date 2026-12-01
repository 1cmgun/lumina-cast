import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_cast/models/media_item.dart';
import 'package:lumina_cast/services/proxy/subtitle_converter.dart';
import 'package:lumina_cast/services/scraper/media_name_parser.dart';

void main() {
  group('MediaNameParser', () {
    test('parses movie title and year', () {
      final res = MediaNameParser.parse(
        'Inception.2010.2160p.UHD.BluRay.x265.DTS-HD.mkv',
      );
      expect(res.mediaType, MediaType.movie);
      expect(res.queryTitle, 'Inception');
      expect(res.year, 2010);
    });

    test('parses TV show SxxExx pattern', () {
      final res = MediaNameParser.parse(
        'Breaking.Bad.S02E05.1080p.WEB-DL.mkv',
      );
      expect(res.mediaType, MediaType.tvEpisode);
      expect(res.queryTitle, 'Breaking Bad');
      expect(res.seasonNumber, 2);
      expect(res.episodeNumber, 5);
    });

    test('parses Chinese episode format with parent folder fallback', () {
      final res = MediaNameParser.parse(
        '第08集.mp4',
        parentFolderName: '三体',
      );
      expect(res.mediaType, MediaType.tvEpisode);
      expect(res.queryTitle, '三体');
      expect(res.seasonNumber, 1);
      expect(res.episodeNumber, 8);
    });
  });

  group('SubtitleConverter', () {
    test('converts SRT timestamps to WebVTT', () {
      const srt = '''1
00:01:02,350 --> 00:01:05,800
Hello World!
''';
      final vtt = SubtitleConverter.toWebVtt(srt, 'srt');
      expect(vtt.startsWith('WEBVTT'), isTrue);
      expect(vtt.contains('00:01:02.350 --> 00:01:05.800'), isTrue);
      expect(vtt.contains('Hello World!'), isTrue);
    });

    test('converts ASS Dialogue lines to WebVTT', () {
      const ass = '''[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:10.50,0:00:13.25,Default,,0,0,0,,{\\pos(100,200)}第一行\\N第二行
''';
      final vtt = SubtitleConverter.toWebVtt(ass, 'ass');
      expect(vtt.contains('00:00:10.500 --> 00:00:13.250'), isTrue);
      expect(vtt.contains('第一行\n第二行'), isTrue);
      expect(vtt.contains('\\pos'), isFalse);
    });
  });
}
