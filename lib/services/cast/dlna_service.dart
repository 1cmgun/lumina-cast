import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../../models/cast_device.dart';

class DlnaPositionInfo {
  const DlnaPositionInfo({
    required this.position,
    required this.duration,
  });

  final Duration position;
  final Duration duration;
}

class SsdpDiscoveryService {
  static const String _ssdpAddress = '239.255.255.250';
  static const int _ssdpPort = 1900;

  Future<List<CastDevice>> discover({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final locations = <String>{};
    RawDatagramSocket? socket;

    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      socket.multicastHops = 4;

      final completer = Completer<void>();
      final sub = socket.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = socket?.receive();
          if (dg == null) return;
          final msg = utf8.decode(dg.data, allowMalformed: true);
          final location = _extractHeader(msg, 'LOCATION');
          if (location != null && location.isNotEmpty) {
            locations.add(location);
          }
        }
      });

      const searchTargets = [
        'urn:schemas-upnp-org:device:MediaRenderer:1',
        'urn:schemas-upnp-org:service:AVTransport:1',
      ];

      for (final st in searchTargets) {
        final payload = 'M-SEARCH * HTTP/1.1\r\n'
            'HOST: $_ssdpAddress:$_ssdpPort\r\n'
            'MAN: "ssdp:discover"\r\n'
            'MX: 3\r\n'
            'ST: $st\r\n\r\n';
        socket.send(
          utf8.encode(payload),
          InternetAddress(_ssdpAddress),
          _ssdpPort,
        );
      }

      Timer(timeout, () {
        if (!completer.isCompleted) completer.complete();
      });
      await completer.future;
      await sub.cancel();
    } catch (_) {
      // Network/multicast permission errors return partial or empty list cleanly.
    } finally {
      socket?.close();
    }

    final devices = <CastDevice>[];
    final seenIds = <String>{};
    await Future.wait(
      locations.map((loc) async {
        final dev = await _fetchDeviceDescription(loc);
        if (dev != null && seenIds.add(dev.id)) {
          devices.add(dev);
        }
      }),
    );
    return devices;
  }

  String? _extractHeader(String message, String headerName) {
    final lines = const LineSplitter().convert(message);
    final upperTarget = '${headerName.toUpperCase()}:';
    for (final line in lines) {
      if (line.toUpperCase().startsWith(upperTarget)) {
        return line.substring(upperTarget.length).trim();
      }
    }
    return null;
  }

  Future<CastDevice?> _fetchDeviceDescription(String locationUrl) async {
    try {
      final uri = Uri.parse(locationUrl);
      final resp = await http.get(uri).timeout(const Duration(seconds: 3));
      if (resp.statusCode != 200) return null;

      final doc = XmlDocument.parse(utf8.decode(resp.bodyBytes));
      final friendlyName = doc.descendants
              .whereType<XmlElement>()
              .where((e) => e.name.local == 'friendlyName')
              .firstOrNull
              ?.innerText
              .trim() ??
          uri.host;

      final modelName = doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'modelName')
          .firstOrNull
          ?.innerText
          .trim();

      final udn = doc.descendants
              .whereType<XmlElement>()
              .where((e) => e.name.local == 'UDN')
              .firstOrNull
              ?.innerText
              .trim() ??
          locationUrl;

      String? avTransportControlUrl;
      String? renderingControlUrl;

      final urlBaseStr = doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'URLBase')
          .firstOrNull
          ?.innerText
          .trim();
      final baseUri =
          (urlBaseStr != null && urlBaseStr.isNotEmpty) ? Uri.parse(urlBaseStr) : uri;

      final services = doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'service');

      for (final svc in services) {
        final serviceType = svc.descendants
                .whereType<XmlElement>()
                .where((e) => e.name.local == 'serviceType')
                .firstOrNull
                ?.innerText
                .trim() ??
            '';
        final controlUrl = svc.descendants
                .whereType<XmlElement>()
                .where((e) => e.name.local == 'controlURL')
                .firstOrNull
                ?.innerText
                .trim() ??
            '';
        if (controlUrl.isEmpty) continue;

        final resolved = baseUri.resolve(controlUrl).toString();
        if (serviceType.contains('AVTransport')) {
          avTransportControlUrl = resolved;
        } else if (serviceType.contains('RenderingControl')) {
          renderingControlUrl = resolved;
        }
      }

      if (avTransportControlUrl == null) return null;

      return CastDevice(
        id: udn,
        name: friendlyName,
        protocol: CastProtocol.dlna,
        host: uri.host,
        modelName: modelName,
        locationUrl: locationUrl,
        avTransportControlUrl: avTransportControlUrl,
        renderingControlUrl: renderingControlUrl,
      );
    } catch (_) {
      return null;
    }
  }
}

class DlnaSoapClient {
  static const String _avTransportUrn =
      'urn:schemas-upnp-org:service:AVTransport:1';
  static const String _renderingControlUrn =
      'urn:schemas-upnp-org:service:RenderingControl:1';

  Future<void> setAVTransportURI({
    required String controlUrl,
    required String mediaUrl,
    required String title,
    required String mimeType,
    String? subtitleUrl,
  }) async {
    final didl = _buildDidlMetadata(
      title: title,
      mediaUrl: mediaUrl,
      mimeType: mimeType,
      subtitleUrl: subtitleUrl,
    );

    final body = '''
<u:SetAVTransportURI xmlns:u="$_avTransportUrn">
  <InstanceID>0</InstanceID>
  <CurrentURI>${_xmlEscape(mediaUrl)}</CurrentURI>
  <CurrentURIMetaData>${_xmlEscape(didl)}</CurrentURIMetaData>
</u:SetAVTransportURI>''';

    await _sendSoapAction(
      controlUrl: controlUrl,
      serviceUrn: _avTransportUrn,
      action: 'SetAVTransportURI',
      bodyXml: body,
    );
  }

  Future<void> play(String controlUrl) async {
    const body = '''
<u:Play xmlns:u="$_avTransportUrn">
  <InstanceID>0</InstanceID>
  <Speed>1</Speed>
</u:Play>''';
    await _sendSoapAction(
      controlUrl: controlUrl,
      serviceUrn: _avTransportUrn,
      action: 'Play',
      bodyXml: body,
    );
  }

  Future<void> pause(String controlUrl) async {
    const body = '''
<u:Pause xmlns:u="$_avTransportUrn">
  <InstanceID>0</InstanceID>
</u:Pause>''';
    await _sendSoapAction(
      controlUrl: controlUrl,
      serviceUrn: _avTransportUrn,
      action: 'Pause',
      bodyXml: body,
    );
  }

  Future<void> stop(String controlUrl) async {
    const body = '''
<u:Stop xmlns:u="$_avTransportUrn">
  <InstanceID>0</InstanceID>
</u:Stop>''';
    await _sendSoapAction(
      controlUrl: controlUrl,
      serviceUrn: _avTransportUrn,
      action: 'Stop',
      bodyXml: body,
    );
  }

  Future<void> seek(String controlUrl, Duration target) async {
    final formatted = _formatDuration(target);
    final body = '''
<u:Seek xmlns:u="$_avTransportUrn">
  <InstanceID>0</InstanceID>
  <Unit>REL_TIME</Unit>
  <Target>$formatted</Target>
</u:Seek>''';
    await _sendSoapAction(
      controlUrl: controlUrl,
      serviceUrn: _avTransportUrn,
      action: 'Seek',
      bodyXml: body,
    );
  }

  Future<DlnaPositionInfo> getPositionInfo(String controlUrl) async {
    const body = '''
<u:GetPositionInfo xmlns:u="$_avTransportUrn">
  <InstanceID>0</InstanceID>
</u:GetPositionInfo>''';
    final respXml = await _sendSoapAction(
      controlUrl: controlUrl,
      serviceUrn: _avTransportUrn,
      action: 'GetPositionInfo',
      bodyXml: body,
    );

    final doc = XmlDocument.parse(respXml);
    final relTime = doc.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'RelTime')
            .firstOrNull
            ?.innerText ??
        '00:00:00';
    final trackDuration = doc.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'TrackDuration')
            .firstOrNull
            ?.innerText ??
        '00:00:00';

    return DlnaPositionInfo(
      position: _parseDuration(relTime),
      duration: _parseDuration(trackDuration),
    );
  }

  Future<String> getTransportState(String controlUrl) async {
    const body = '''
<u:GetTransportInfo xmlns:u="$_avTransportUrn">
  <InstanceID>0</InstanceID>
</u:GetTransportInfo>''';
    final respXml = await _sendSoapAction(
      controlUrl: controlUrl,
      serviceUrn: _avTransportUrn,
      action: 'GetTransportInfo',
      bodyXml: body,
    );
    final doc = XmlDocument.parse(respXml);
    return doc.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'CurrentTransportState')
            .firstOrNull
            ?.innerText
            .trim() ??
        'UNKNOWN';
  }

  Future<void> setVolume(String renderingControlUrl, int volume) async {
    final clamped = volume.clamp(0, 100);
    final body = '''
<u:SetVolume xmlns:u="$_renderingControlUrn">
  <InstanceID>0</InstanceID>
  <Channel>Master</Channel>
  <DesiredVolume>$clamped</DesiredVolume>
</u:SetVolume>''';
    await _sendSoapAction(
      controlUrl: renderingControlUrl,
      serviceUrn: _renderingControlUrn,
      action: 'SetVolume',
      bodyXml: body,
    );
  }

  Future<String> _sendSoapAction({
    required String controlUrl,
    required String serviceUrn,
    required String action,
    required String bodyXml,
  }) async {
    final envelope = '''<?xml version="1.0" encoding="utf-8"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body>
    $bodyXml
  </s:Body>
</s:Envelope>''';

    final resp = await http
        .post(
          Uri.parse(controlUrl),
          headers: {
            'Content-Type': 'text/xml; charset="utf-8"',
            'SOAPACTION': '"$serviceUrn#$action"',
          },
          body: utf8.encode(envelope),
        )
        .timeout(const Duration(seconds: 6));

    if (resp.statusCode >= 400) {
      throw HttpException(
        'DLNA SOAP $action failed (${resp.statusCode}): ${resp.body}',
      );
    }
    return utf8.decode(resp.bodyBytes);
  }

  String _buildDidlMetadata({
    required String title,
    required String mediaUrl,
    required String mimeType,
    String? subtitleUrl,
  }) {
    final subXml = (subtitleUrl != null && subtitleUrl.isNotEmpty)
        ? '<sec:CaptionInfoEx sec:type="vtt">${_xmlEscape(subtitleUrl)}</sec:CaptionInfoEx>'
            '<res protocolInfo="http-get:*:text/vtt:*">${_xmlEscape(subtitleUrl)}</res>'
        : '';

    return '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" '
        'xmlns:sec="http://www.sec.co.kr/">'
        '<item id="0" parentID="-1" restricted="1">'
        '<dc:title>${_xmlEscape(title)}</dc:title>'
        '<upnp:class>object.item.videoItem</upnp:class>'
        '<res protocolInfo="http-get:*:$mimeType:*">${_xmlEscape(mediaUrl)}</res>'
        '$subXml'
        '</item></DIDL-Lite>';
  }

  String _xmlEscape(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  String _formatDuration(Duration d) {
    final h = d.inHours.toString().padLeft(2, '0');
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  Duration _parseDuration(String raw) {
    final parts = raw.trim().split(':');
    if (parts.length != 3) return Duration.zero;
    final h = int.tryParse(parts[0]) ?? 0;
    final m = int.tryParse(parts[1]) ?? 0;
    final secPart = parts[2].split('.').first;
    final s = int.tryParse(secPart) ?? 0;
    return Duration(hours: h, minutes: m, seconds: s);
  }
}
