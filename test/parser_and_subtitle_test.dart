import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_cast/core/constants.dart';
import 'package:lumina_cast/models/cast_device.dart';
import 'package:lumina_cast/models/media_item.dart';
import 'package:lumina_cast/services/cast/dlna_service.dart';
import 'package:lumina_cast/services/proxy/subtitle_converter.dart';
import 'package:lumina_cast/services/scraper/media_name_parser.dart';
import 'package:lumina_cast/services/scraper/metadata_source.dart';
import 'package:lumina_cast/services/scraper/title_matcher.dart';
import 'package:lumina_cast/services/scraper/tmdb_service.dart';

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

    test('parses double episode files', () {
      final res = MediaNameParser.parse('The.Bear.S01E01E02.1080p.mkv');
      expect(res.mediaType, MediaType.tvEpisode);
      expect(res.queryTitle, 'The Bear');
      expect(res.seasonNumber, 1);
      expect(res.episodeNumber, 1);
      expect(res.episodeEndNumber, 2);
    });

    test('parses NxNN form', () {
      final res = MediaNameParser.parse('Friends.3x14.DVDRip.avi');
      expect(res.mediaType, MediaType.tvEpisode);
      expect(res.seasonNumber, 3);
      expect(res.episodeNumber, 14);
    });

    test('parses Season/Episode wording', () {
      final res = MediaNameParser.parse('The Wire Season 4 Episode 9.mkv');
      expect(res.mediaType, MediaType.tvEpisode);
      expect(res.queryTitle, 'The Wire');
      expect(res.seasonNumber, 4);
      expect(res.episodeNumber, 9);
    });

    test('parses EP marker', () {
      final res = MediaNameParser.parse('Some Show EP07 720p.mkv');
      expect(res.mediaType, MediaType.tvEpisode);
      expect(res.queryTitle, 'Some Show');
      expect(res.episodeNumber, 7);
    });

    test('parses Chinese numerals in season and episode', () {
      final res = MediaNameParser.parse('庆余年.第二季.第三集.mp4');
      expect(res.mediaType, MediaType.tvEpisode);
      expect(res.queryTitle, '庆余年');
      expect(res.seasonNumber, 2);
      expect(res.episodeNumber, 3);
    });

    test('parses anime style numbering with release group prefix', () {
      final res = MediaNameParser.parse(
        '[Nekomoe] 进击的巨人 - 05 [1080p].mkv',
        parentFolderName: '进击的巨人',
      );
      expect(res.mediaType, MediaType.tvEpisode);
      expect(res.queryTitle, '进击的巨人');
      expect(res.episodeNumber, 5);
    });

    test('takes season number from parent folder', () {
      final res = MediaNameParser.parse(
        '05.mkv',
        parentFolderName: 'Season 3',
      );
      expect(res.mediaType, MediaType.tvEpisode);
      expect(res.seasonNumber, 3);
      expect(res.episodeNumber, 5);
    });

    test('does not treat a movie year as an episode number', () {
      final res = MediaNameParser.parse('Dune.Part.Two.2024.2160p.mkv');
      expect(res.mediaType, MediaType.movie);
      expect(res.year, 2024);
    });

    test('strips Chinese noise words from the search title', () {
      final res = MediaNameParser.parse('流浪地球2.国语中字.1080p.mp4');
      expect(res.mediaType, MediaType.movie);
      expect(res.queryTitle, '流浪地球2');
    });
  });

  group('TitleMatcher', () {
    test('exact match scores highest', () {
      final exact = TitleMatcher.score(query: 'The Office', title: 'The Office');
      final partial =
          TitleMatcher.score(query: 'The Office', title: 'The Office US');
      expect(exact, greaterThan(partial));
      expect(exact, greaterThanOrEqualTo(1.0));
    });

    test('matching year boosts the score', () {
      final withYear = TitleMatcher.score(
        query: 'Dune',
        title: 'Dune',
        queryYear: 2021,
        candidateYear: 2021,
      );
      final wrongYear = TitleMatcher.score(
        query: 'Dune',
        title: 'Dune',
        queryYear: 2021,
        candidateYear: 1984,
      );
      expect(withYear, greaterThan(wrongYear));
    });

    test('handles CJK titles without spaces', () {
      final score = TitleMatcher.score(
        query: '流浪地球',
        title: '流浪地球',
        queryYear: 2019,
        candidateYear: 2019,
      );
      expect(score, greaterThan(0.9));
    });

    test('sequel titles stay distinguishable', () {
      final original = TitleMatcher.similarity('流浪地球', '流浪地球');
      final sequel = TitleMatcher.similarity('流浪地球', '流浪地球2');
      expect(original, greaterThan(sequel));
    });
  });

  group('NfoMetadata', () {
    test('reads movie nfo fields', () {
      final nfo = NfoMetadata.parse(
        '<movie><title>沙丘</title><year>2021</year>'
        '<uniqueid type="tmdb">438631</uniqueid></movie>',
      );
      expect(nfo, isNotNull);
      expect(nfo!.title, '沙丘');
      expect(nfo.year, 2021);
      expect(nfo.tmdbId, 438631);
      expect(nfo.kind, isNull);
    });

    test('reads episode nfo fields', () {
      final nfo = NfoMetadata.parse(
        '<episodedetails><title>试播集</title><showtitle>绝命毒师</showtitle>'
        '<season>1</season><episode>1</episode></episodedetails>',
      );
      expect(nfo, isNotNull);
      expect(nfo!.searchTitle, '绝命毒师');
      expect(nfo.season, 1);
      expect(nfo.episode, 1);
      expect(nfo.kind, 'tv');
    });

    test('returns null for broken nfo', () {
      expect(NfoMetadata.parse('<movie><title>未闭合'), isNull);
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

  group('SsdpDiscoveryService', () {
    test('diagnostics distinguish description failures from non-renderers', () {
      const report = DlnaDiscoveryReport(
        devices: [], localIps: [], rawLocationsCount: 3,
        nativePacketCount: 8, lockAcquired: true,
        descriptionFailures: 1, nonRendererDescriptions: 2,
      );
      final summary = report.toSummaryString();
      expect(summary, contains('描述地址: 3'));
      expect(summary, contains('描述读取失败: 1'));
      expect(summary, contains('无播放服务: 2'));
      expect(summary, contains('渲染器: 0'));
      // 诊断行带版本号，截图即可确认手机上装的是哪一版
      expect(summary, contains('v${AppConstants.appVersion}'));
    });

    test('HTML instead of a device description is a read failure', () {
      expect(() => SsdpDiscoveryService.parseDeviceDescriptionXml(
        '<html><body>Login</body></html>', Uri.parse('http://192.168.1.2/')),
        throwsFormatException);
    });

    test('does not list a UPnP media server without AVTransport', () {
      const xml = '<root><device><serviceList><service>'
          '<serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType>'
          '<controlURL>/control</controlURL>'
          '</service></serviceList></device></root>';
      expect(SsdpDiscoveryService.parseDeviceDescriptionXml(xml,
          Uri.parse('http://192.168.1.2/device.xml')), isNull);
    });

    test('extracts LOCATION header case-insensitively', () {
      const msg = 'HTTP/1.1 200 OK\r\n'
          'CACHE-CONTROL: max-age=1800\r\n'
          'location: http://192.168.1.50:49152/description.xml\r\n'
          'ST: ssdp:all\r\n\r\n';
      expect(
        SsdpDiscoveryService.extractHeader(msg, 'LOCATION'),
        'http://192.168.1.50:49152/description.xml',
      );
    });

    test('parses nested deviceList and ignores loopback URLBase', () {
      const xml = '\uFEFF<?xml version="1.0" encoding="utf-8"?>\n'
          '<root xmlns="urn:schemas-upnp-org:device-1-0">'
          '<URLBase>http://127.0.0.1:49152/</URLBase>'
          '<device>'
          '  <friendlyName>Parent Box</friendlyName>'
          '  <deviceList>'
          '    <device>'
          '      <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>'
          '      <friendlyName>客厅小米电视</friendlyName>'
          '      <modelName>MiTV4</modelName>'
          '      <UDN>uuid:1234-5678</UDN>'
          '      <serviceList>'
          '        <service>'
          '          <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>'
          '          <controlURL>/upnp/control/AVTransport1</controlURL>'
          '        </service>'
          '        <service>'
          '          <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>'
          '          <controlURL>/upnp/control/RenderingControl1</controlURL>'
          '        </service>'
          '      </serviceList>'
          '    </device>'
          '  </deviceList>'
          '</device>'
          '</root>';

      final dev = SsdpDiscoveryService.parseDeviceDescriptionXml(
        xml,
        Uri.parse('http://192.168.1.88:49152/description.xml'),
      );

      expect(dev, isNotNull);
      expect(dev!.id, 'uuid:1234-5678');
      expect(dev.name, '客厅小米电视');
      expect(dev.modelName, 'MiTV4');
      expect(dev.protocol, CastProtocol.dlna);
      expect(
        dev.avTransportControlUrl,
        'http://192.168.1.88:49152/upnp/control/AVTransport1',
      );
      expect(
        dev.renderingControlUrl,
        'http://192.168.1.88:49152/upnp/control/RenderingControl1',
      );
    });

    test('falls back to any controlURL when serviceType is non-standard', () {
      // 极光快投这类投屏器的描述里 serviceType 是简写/非标准，但设备本身
      // 仍是渲染器（deviceType 含 MediaRenderer）。宽松回退只应在这个前提下生效。
      const xml = '<root><device>'
          '<deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>'
          '<friendlyName>极光快投</friendlyName>'
          '<serviceList><service>'
          '<controlURL>/avtransport/control</controlURL>'
          '</service></serviceList>'
          '</device></root>';
      final dev = SsdpDiscoveryService.parseDeviceDescriptionXml(
        xml,
        Uri.parse('http://192.168.1.66:1900/description.xml'),
      );
      expect(dev, isNotNull);
      expect(dev!.name, '极光快投');
      expect(
        dev.avTransportControlUrl,
        'http://192.168.1.66:1900/avtransport/control',
      );
    });

    test('outcome text explains an empty scan instead of just saying none', () {
      const noReply = DlnaDiscoveryReport(
        devices: [],
        localIps: ['192.168.1.5'],
        rawLocationsCount: 0,
        nativePacketCount: 0,
        lockAcquired: true,
        unicastDisabled: false,
      );
      expect(noReply.describeOutcome(), contains('同一网段'));
      expect(noReply.toSummaryString(), contains('单播: 0'));

      // 单播被跳过时（如已发现设备 / iOS）不应打印单播计数
      const skipped = DlnaDiscoveryReport(
        devices: [],
        localIps: ['192.168.1.5'],
        rawLocationsCount: 0,
        nativePacketCount: 0,
        lockAcquired: true,
      );
      expect(skipped.toSummaryString(), isNot(contains('单播')));

      const onlyFailures = DlnaDiscoveryReport(
        devices: [],
        localIps: ['192.168.1.5'],
        rawLocationsCount: 2,
        nativePacketCount: 2,
        lockAcquired: true,
        descriptionFailures: 2,
      );
      expect(onlyFailures.describeOutcome(), contains('全部读取失败'));

      const noAv = DlnaDiscoveryReport(
        devices: [],
        localIps: ['192.168.1.5'],
        rawLocationsCount: 2,
        nativePacketCount: 2,
        lockAcquired: true,
        nonRendererDescriptions: 2,
      );
      expect(noAv.describeOutcome(), contains('AVTransport'));
    });

    test('sanitizes invisible characters in LOCATION before parsing', () {
      // 部分电视/投屏器在 LOCATION 前夹了零宽空格、BOM、NBSP，Uri.parse
      // 会报 "Scheme not starting with alphabetic character"。
      const dirty = '\u200B\uFEFF\u00A0http://192.168.123.174:49152/description.xml';
      final cleaned = SsdpDiscoveryService.sanitizeLocationUrl(dirty);
      expect(cleaned, 'http://192.168.123.174:49152/description.xml');
      final uri = Uri.parse(cleaned);
      expect(uri.host, '192.168.123.174');
      expect(uri.port, 49152);
      expect(uri.path, '/description.xml');

      // 缺少 scheme 时补 http://，//host 形式补 http:
      expect(
        SsdpDiscoveryService.sanitizeLocationUrl('192.168.1.9:49152/description.xml'),
        'http://192.168.1.9:49152/description.xml',
      );
      expect(
        SsdpDiscoveryService.sanitizeLocationUrl('//192.168.1.9:49152/description.xml'),
        'http://192.168.1.9:49152/description.xml',
      );
      expect(SsdpDiscoveryService.sanitizeLocationUrl('  \u200B '), '');

      // 任意前缀（乱码替换符、中文、标点）都截到第一个 http:// 为止
      expect(
        SsdpDiscoveryService.sanitizeLocationUrl(
            '\uFFFD乱码http://192.168.1.9:49152/description.xml'),
        'http://192.168.1.9:49152/description.xml',
      );
      expect(
        SsdpDiscoveryService.sanitizeLocationUrl(
            'LOCATION: https://192.168.1.9:49152/description.xml'),
        'https://192.168.1.9:49152/description.xml',
      );
    });

    test('outcome text blames a malformed LOCATION when parsing failed', () {
      const report = DlnaDiscoveryReport(
        devices: [],
        localIps: ['192.168.123.79'],
        rawLocationsCount: 2,
        nativePacketCount: 43,
        lockAcquired: true,
        descriptionFailures: 2,
        errors: [
          'desc(\\u200Bhttp://192.168.123.174:49152/description.xml) 地址无法解析',
          'desc(\\uFEFFhttp://192.168.123.175:49152/description.xml) 地址无法解析',
        ],
      );
      expect(report.describeOutcome(), contains('地址格式异常'));
    });

    test('resolves controlURL written without a scheme (极光快投 quirk)', () {
      final base = Uri.parse('http://192.168.123.174:49152/description.xml');
      expect(
        SsdpDiscoveryService.resolveControlUrl(
            base, '192.168.123.174:49152/avtransport/control'),
        'http://192.168.123.174:49152/avtransport/control',
      );
      expect(
        SsdpDiscoveryService.resolveControlUrl(base, '192.168.123.174:49152'),
        'http://192.168.123.174:49152',
      );
      expect(
        SsdpDiscoveryService.resolveControlUrl(base, '/upnp/control/AVTransport1'),
        'http://192.168.123.174:49152/upnp/control/AVTransport1',
      );
      expect(
        SsdpDiscoveryService.resolveControlUrl(
            base, '//192.168.123.174:49152/avtransport/control'),
        'http://192.168.123.174:49152/avtransport/control',
      );
      expect(
        SsdpDiscoveryService.resolveControlUrl(
            base, '\u200B192.168.123.174:49152/avtransport/control'),
        'http://192.168.123.174:49152/avtransport/control',
      );
      expect(SsdpDiscoveryService.resolveControlUrl(base, '   '), isNull);
    });

    test('resolves HappyCast _urn: controlURL relative to the description', () {
      // 极光快投(175) 的真实描述：controlURL 是
      // `_urn:schemas-upnp-org:service:AVTransport_control`。
      // `Uri.resolve` 把 `_urn:` 当成非法 scheme 抛
      // "Scheme not starting with alphabetic character"（用户截图里的那条）。
      final base = Uri.parse('http://192.168.123.174:49152/description.xml');
      expect(
        SsdpDiscoveryService.resolveControlUrl(
            base, '_urn:schemas-upnp-org:service:AVTransport_control'),
        'http://192.168.123.174:49152/'
        '_urn:schemas-upnp-org:service:AVTransport_control',
      );
      expect(
        SsdpDiscoveryService.resolveControlUrl(
            base, '_urn:schemas-upnp-org:service:RenderingControl_control'),
        'http://192.168.123.174:49152/'
        '_urn:schemas-upnp-org:service:RenderingControl_control',
      );
      final nested =
          Uri.parse('http://192.168.123.174:49152/dlna/Render/description.xml');
      expect(
        SsdpDiscoveryService.resolveControlUrl(
            nested, '_urn:schemas-upnp-org:service:AVTransport_control'),
        'http://192.168.123.174:49152/dlna/Render/'
        '_urn:schemas-upnp-org:service:AVTransport_control',
      );
    });

    test('parses the real 极光快投(175) description with _urn controlURLs', () {
      const xml = '<?xml version="1.0"?>\r\n'
          '<root xmlns="urn:schemas-upnp-org:device-1-0">\r\n'
          '<specVersion><major>1</major><minor>0</minor></specVersion>\r\n'
          '<device>\r\n'
          '<deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>\r\n'
          '<presentationURL>/</presentationURL>\r\n'
          '<friendlyName>极光快投(175)</friendlyName>\r\n'
          '<manufacturer>LEBO</manufacturer>\r\n'
          '<modelName>HappyCast</modelName>\r\n'
          '<UDN>uuid:F7CA5454-3F48-4390-8009-ec45fb45625e</UDN>\r\n'
          '<serviceList>\r\n'
          '<service>\r\n'
          '<serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>\r\n'
          '<serviceId>urn:upnp-org:serviceId:AVTransport</serviceId>\r\n'
          '<SCPDURL>/dlna/Render/AVTransport_scpd.xml</SCPDURL>\r\n'
          '<controlURL>_urn:schemas-upnp-org:service:AVTransport_control</controlURL>\r\n'
          '<eventSubURL>_urn:schemas-upnp-org:service:AVTransport_event</eventSubURL>\r\n'
          '</service>\r\n'
          '<service>\r\n'
          '<serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType>\r\n'
          '<controlURL>_urn:schemas-upnp-org:service:ConnectionManager_control</controlURL>\r\n'
          '</service>\r\n'
          '<service>\r\n'
          '<serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>\r\n'
          '<controlURL>_urn:schemas-upnp-org:service:RenderingControl_control</controlURL>\r\n'
          '</service>\r\n'
          '</serviceList>\r\n'
          '</device>\r\n'
          '</root>';
      final info = DescriptionInfo();
      final dev = SsdpDiscoveryService.parseDeviceDescriptionXml(
        xml,
        Uri.parse('http://192.168.123.174:49152/description.xml'),
        infoOut: info,
      );
      expect(dev, isNotNull);
      expect(dev!.name, '极光快投(175)');
      expect(dev.id, 'uuid:F7CA5454-3F48-4390-8009-ec45fb45625e');
      expect(
        dev.avTransportControlUrl,
        'http://192.168.123.174:49152/'
        '_urn:schemas-upnp-org:service:AVTransport_control',
      );
      expect(
        dev.renderingControlUrl,
        'http://192.168.123.174:49152/'
        '_urn:schemas-upnp-org:service:RenderingControl_control',
      );
      expect(info.services, hasLength(3));
      expect(
        info.services.first,
        'urn:schemas-upnp-org:service:AVTransport:1 -> '
        '_urn:schemas-upnp-org:service:AVTransport_control',
      );
    });

    test('parses a description whose controlURL lacks the http:// prefix', () {
      // 极光快投的描述里 controlURL 写成 host:port/path，以前
      // baseUri.resolve 会抛 FormatException，整台设备被当成读取失败。
      const xml = '<root><device>'
          '<deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>'
          '<friendlyName>极光快投</friendlyName>'
          '<UDN>uuid:aurora-175</UDN>'
          '<serviceList><service>'
          '<serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>'
          '<controlURL>192.168.123.174:49152/avtransport/control</controlURL>'
          '</service></serviceList>'
          '</device></root>';
      final dev = SsdpDiscoveryService.parseDeviceDescriptionXml(
        xml,
        Uri.parse('http://192.168.123.174:49152/description.xml'),
      );
      expect(dev, isNotNull);
      expect(dev!.name, '极光快投');
      expect(
        dev.avTransportControlUrl,
        'http://192.168.123.174:49152/avtransport/control',
      );
    });

    test('records the device service list even when AVTransport is missing', () {
      // 诊断面板要能展示设备自己声明的服务，即便它被判定为"非渲染器"。
      const xml = '<root><device>'
          '<deviceType>urn:schemas-upnp-org:device:MediaServer:1</deviceType>'
          '<friendlyName>客厅电视</friendlyName>'
          '<serviceList><service>'
          '<serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType>'
          '<controlURL>/upnp/control/ContentDirectory1</controlURL>'
          '</service></serviceList>'
          '</device></root>';
      final info = DescriptionInfo();
      final dev = SsdpDiscoveryService.parseDeviceDescriptionXml(
        xml,
        Uri.parse('http://192.168.1.9:49152/description.xml'),
        infoOut: info,
      );
      expect(dev, isNull);
      expect(info.friendlyName, '客厅电视');
      expect(info.deviceType, contains('MediaServer'));
      expect(info.services, hasLength(1));
      expect(info.services.single, contains('ContentDirectory'));
      expect(info.services.single, contains('/upnp/control/ContentDirectory1'));
    });

    test('probe info exposes identity and services for a renderer', () {
      const xml = '<root><device>'
          '<deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>'
          '<friendlyName>极光快投</friendlyName>'
          '<serviceList><service>'
          '<serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>'
          '<controlURL>192.168.123.174:49152/avtransport/control</controlURL>'
          '</service></serviceList>'
          '</device></root>';
      final info = DescriptionInfo();
      final dev = SsdpDiscoveryService.parseDeviceDescriptionXml(
        xml,
        Uri.parse('http://192.168.123.174:49152/description.xml'),
        infoOut: info,
      );
      expect(dev, isNotNull);
      expect(info.friendlyName, '极光快投');
      expect(info.services.single,
          'urn:schemas-upnp-org:service:AVTransport:1 -> 192.168.123.174:49152/avtransport/control');
      final probe = DlnaDescriptionProbe(
        location: 'http://192.168.123.174:49152/description.xml',
        device: dev,
        friendlyName: info.friendlyName,
        deviceType: info.deviceType,
        services: info.services,
      );
      expect(probe.ok, isTrue);
    });
  });
  group('ScrapeRouter', () {
    test('routes anime titles to Bangumi first in auto mode', () {
      final order = ScrapeRouter.orderFor(
        mode: ScrapeSourceMode.auto,
        title: '进击的巨人',
      );
      expect(order.first, MetadataProvider.bangumi);
      expect(order, contains(MetadataProvider.tmdb));
    });

    test('routes western movies to TMDB first in auto mode', () {
      final order = ScrapeRouter.orderFor(
        mode: ScrapeSourceMode.auto,
        title: 'Inception',
      );
      expect(order.first, MetadataProvider.tmdb);
      expect(order, contains(MetadataProvider.bangumi));
    });

    test('detects fansub release tags', () {
      expect(
        ScrapeRouter.looksAsian('Some Anime', fileName: '[Lilith-Raws] Show - 01 [BDRip 1080p].mkv'),
        isTrue,
      );
      expect(ScrapeRouter.looksAsian('The Office'), isFalse);
    });

    test('honours explicit single-source modes', () {
      expect(
        ScrapeRouter.orderFor(
          mode: ScrapeSourceMode.tmdbOnly,
          title: '进击的巨人',
        ),
        [MetadataProvider.tmdb],
      );
      expect(
        ScrapeRouter.orderFor(
          mode: ScrapeSourceMode.bangumiOnly,
          title: 'Inception',
        ),
        [MetadataProvider.bangumi],
      );
    });

    test('parses mode ids with a safe default', () {
      expect(ScrapeSourceModeLabel.fromId('bangumiOnly'),
          ScrapeSourceMode.bangumiOnly);
      expect(ScrapeSourceModeLabel.fromId('nonsense'), ScrapeSourceMode.auto);
      expect(ScrapeSourceModeLabel.fromId(null), ScrapeSourceMode.auto);
    });

    test('falls back to Bangumi when no TMDB key is configured', () {
      // Auto mode routes a western-looking movie to TMDB first; without a
      // key Bangumi must still run so the library is not left empty.
      final order = ScrapeRouter.effectiveOrder(
        mode: ScrapeSourceMode.auto,
        title: 'Inception',
        fileName: 'Inception.2010.2160p.mkv',
        tmdbKeyConfigured: false,
      );
      expect(order, [MetadataProvider.bangumi]);
    });

    test('keeps the configured order when a TMDB key exists', () {
      expect(
        ScrapeRouter.effectiveOrder(
          mode: ScrapeSourceMode.auto,
          title: 'Inception',
          fileName: 'Inception.2010.mkv',
          tmdbKeyConfigured: true,
        ),
        [MetadataProvider.tmdb, MetadataProvider.bangumi],
      );
      expect(
        ScrapeRouter.effectiveOrder(
          mode: ScrapeSourceMode.bangumiOnly,
          title: '进击的巨人',
          tmdbKeyConfigured: false,
        ),
        [MetadataProvider.bangumi],
      );
      expect(
        ScrapeRouter.effectiveOrder(
          mode: ScrapeSourceMode.tmdbOnly,
          title: 'Inception',
          tmdbKeyConfigured: false,
        ),
        [MetadataProvider.bangumi],
      );
    });
  });

  group('TitleMatcher', () {
    test('scores an exact CJK title highly', () {
      expect(TitleMatcher.similarity('三体', '三体'), 1.0);
    });

    test('penalises a large year difference', () {
      final same = TitleMatcher.score(
        query: 'Dune',
        title: 'Dune',
        queryYear: 2021,
        candidateYear: 2021,
      );
      final far = TitleMatcher.score(
        query: 'Dune',
        title: 'Dune',
        queryYear: 2021,
        candidateYear: 1984,
      );
      expect(same, greaterThan(far));
    });
  });

  group('MediaItem provider keys', () {
    MediaItem build({
      String? source,
      String? sourceId,
      int? tmdbId,
      String? tmdbKind,
    }) {
      return MediaItem(
        id: 'a',
        sourceId: 's',
        remotePath: '/x.mkv',
        fileName: 'x.mkv',
        extension: 'mkv',
        mediaType: MediaType.tvEpisode,
        seriesName: 'Show',
        tmdbId: tmdbId,
        tmdbKind: tmdbKind,
        metadataSource: source,
        metadataSourceId: sourceId,
      );
    }

    test('groups episodes by Bangumi subject id', () {
      expect(
        build(source: 'bangumi', sourceId: '123').seriesKey,
        'src:bangumi:123',
      );
    });

    test('still prefers the TMDB id when present', () {
      expect(
        build(tmdbId: 42, tmdbKind: 'tv').seriesKey,
        'tv:42',
      );
    });
  });
  group('ScrapeRouter', () {
    test('routes anime titles to Bangumi first in auto mode', () {
      final order = ScrapeRouter.orderFor(
        mode: ScrapeSourceMode.auto,
        title: '进击的巨人',
      );
      expect(order.first, MetadataProvider.bangumi);
      expect(order, contains(MetadataProvider.tmdb));
    });

    test('routes western movies to TMDB first in auto mode', () {
      final order = ScrapeRouter.orderFor(
        mode: ScrapeSourceMode.auto,
        title: 'Inception',
      );
      expect(order.first, MetadataProvider.tmdb);
      expect(order, contains(MetadataProvider.bangumi));
    });

    test('detects fansub release tags', () {
      expect(
        ScrapeRouter.looksAsian('Some Anime', fileName: '[Lilith-Raws] Show - 01 [BDRip 1080p].mkv'),
        isTrue,
      );
      expect(ScrapeRouter.looksAsian('The Office'), isFalse);
    });

    test('honours explicit single-source modes', () {
      expect(
        ScrapeRouter.orderFor(
          mode: ScrapeSourceMode.tmdbOnly,
          title: '进击的巨人',
        ),
        [MetadataProvider.tmdb],
      );
      expect(
        ScrapeRouter.orderFor(
          mode: ScrapeSourceMode.bangumiOnly,
          title: 'Inception',
        ),
        [MetadataProvider.bangumi],
      );
    });

    test('parses mode ids with a safe default', () {
      expect(ScrapeSourceModeLabel.fromId('bangumiOnly'),
          ScrapeSourceMode.bangumiOnly);
      expect(ScrapeSourceModeLabel.fromId('nonsense'), ScrapeSourceMode.auto);
      expect(ScrapeSourceModeLabel.fromId(null), ScrapeSourceMode.auto);
    });
  });

  group('TitleMatcher', () {
    test('scores an exact CJK title highly', () {
      expect(TitleMatcher.similarity('三体', '三体'), 1.0);
    });

    test('penalises a large year difference', () {
      final same = TitleMatcher.score(
        query: 'Dune',
        title: 'Dune',
        queryYear: 2021,
        candidateYear: 2021,
      );
      final far = TitleMatcher.score(
        query: 'Dune',
        title: 'Dune',
        queryYear: 2021,
        candidateYear: 1984,
      );
      expect(same, greaterThan(far));
    });
  });

  group('MediaItem provider keys', () {
    MediaItem build({
      String? source,
      String? sourceId,
      int? tmdbId,
      String? tmdbKind,
    }) {
      return MediaItem(
        id: 'a',
        sourceId: 's',
        remotePath: '/x.mkv',
        fileName: 'x.mkv',
        extension: 'mkv',
        mediaType: MediaType.tvEpisode,
        seriesName: 'Show',
        tmdbId: tmdbId,
        tmdbKind: tmdbKind,
        metadataSource: source,
        metadataSourceId: sourceId,
      );
    }

    test('groups episodes by Bangumi subject id', () {
      expect(
        build(source: 'bangumi', sourceId: '123').seriesKey,
        'src:bangumi:123',
      );
    });

    test('still prefers the TMDB id when present', () {
      expect(
        build(tmdbId: 42, tmdbKind: 'tv').seriesKey,
        'tv:42',
      );
    });
  });
}
