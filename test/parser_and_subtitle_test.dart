import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_cast/models/cast_device.dart';
import 'package:lumina_cast/models/media_item.dart';
import 'package:lumina_cast/services/cast/dlna_service.dart';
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
  });
}
