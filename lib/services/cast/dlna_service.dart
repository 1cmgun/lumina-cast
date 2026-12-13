import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/services.dart';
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

class DlnaDiscoveryReport {
  const DlnaDiscoveryReport({
    required this.devices,
    required this.localIps,
    required this.rawLocationsCount,
    required this.nativePacketCount,
    required this.lockAcquired,
    this.descriptionFailures = 0,
    this.nonRendererDescriptions = 0,
    this.errors = const [],
  });

  final List<CastDevice> devices;
  final List<String> localIps;
  final int rawLocationsCount;
  final int nativePacketCount;
  final bool lockAcquired;
  final int descriptionFailures;
  final int nonRendererDescriptions;
  final List<String> errors;

  String toSummaryString() {
    final ipText = localIps.isEmpty ? '无局域网IP' : localIps.join(', ');
    final lockText = Platform.isAndroid
        ? (lockAcquired ? '组播锁:已开启' : '组播锁:未开启')
        : 'iOS组播';
    final packets = Platform.isAndroid ? ' · 原生应答/通告: $nativePacketCount' : '';
    return '本机: $ipText · $lockText$packets · 描述地址: $rawLocationsCount'
        ' · 描述读取失败: $descriptionFailures · 无播放服务: $nonRendererDescriptions'
        ' · 渲染器: ${devices.length}';
  }
}

class SsdpDiscoveryService {
  static const String _ssdpAddress = '239.255.255.250';
  static const int _ssdpPort = 1900;
  static const MethodChannel _nativeSsdpChannel =
      MethodChannel('com.luminacast/dlna_ssdp');

  static const List<String> _searchTargets = [
    'ssdp:all',
    'upnp:rootdevice',
    'urn:schemas-upnp-org:device:MediaRenderer:1',
    'urn:schemas-upnp-org:service:AVTransport:1',
  ];

  Future<List<CastDevice>> discover({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final report = await discoverWithReport(timeout: timeout);
    return report.devices;
  }

  Future<DlnaDiscoveryReport> discoverWithReport({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final locations = <String>{};
    final errors = <String>[];
    final localIps = <String>[];
    var nativePacketCount = 0;
    var lockAcquired = !Platform.isAndroid;

    // Run Dart multi-interface SSDP discovery & Android native MulticastSocket discovery in parallel.
    final nativeFuture = _discoverViaNativeChannel(timeout);
    final dartFuture = _discoverViaDartSockets(
      timeout: timeout,
      localIpsOut: localIps,
      errorsOut: errors,
    );

    final results = await Future.wait([nativeFuture, dartFuture]);
    final nativeResult = results[0] as _NativeSsdpResult;
    final dartLocations = results[1] as Set<String>;

    locations.addAll(nativeResult.locations);
    locations.addAll(dartLocations);
    nativePacketCount = nativeResult.packetCount;
    if (Platform.isAndroid) {
      lockAcquired = nativeResult.lockAcquired;
    }
    errors.addAll(nativeResult.errors);

    final devices = <CastDevice>[];
    final seenIds = <String>{};
    final descriptionErrors = <String>[];
    var withPlaybackService = 0;

    await Future.wait(
      locations.map((loc) async {
        final dev = await _fetchDeviceDescription(loc, errorsOut: descriptionErrors);
        if (dev == null) return;
        withPlaybackService++;
        if (seenIds.add(dev.id)) devices.add(dev);
      }),
    );
    errors.addAll(descriptionErrors);

    return DlnaDiscoveryReport(
      descriptionFailures: descriptionErrors.length,
      nonRendererDescriptions: locations.length - descriptionErrors.length - withPlaybackService,
      devices: devices,
      localIps: localIps,
      rawLocationsCount: locations.length,
      nativePacketCount: nativePacketCount,
      lockAcquired: lockAcquired,
      errors: errors,
    );
  }

  Future<CastDevice?> probeLocationUrl(String rawUrl) async {
    var trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      trimmed = 'http://$trimmed';
    }
    return _fetchDeviceDescription(trimmed);
  }

  Future<_NativeSsdpResult> _discoverViaNativeChannel(Duration timeout) async {
    if (!Platform.isAndroid) {
      return const _NativeSsdpResult();
    }
    try {
      final raw = await _nativeSsdpChannel.invokeMapMethod<dynamic, dynamic>(
        'discoverLocations',
        {'timeoutMs': timeout.inMilliseconds},
      );
      if (raw == null) return const _NativeSsdpResult();
      final locs = (raw['locations'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList();
      final errs = (raw['errors'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList();
      return _NativeSsdpResult(
        locations: locs,
        lockAcquired: raw['lockAcquired'] as bool? ?? false,
        packetCount: (raw['packetCount'] as num?)?.toInt() ?? 0,
        errors: errs,
      );
    } on MissingPluginException {
      return const _NativeSsdpResult();
    } catch (e) {
      return _NativeSsdpResult(errors: ['native_ssdp: $e']);
    }
  }

  Future<Set<String>> _discoverViaDartSockets({
    required Duration timeout,
    required List<String> localIpsOut,
    required List<String> errorsOut,
  }) async {
    final locations = <String>{};
    final sockets = <RawDatagramSocket>[];
    final subs = <StreamSubscription<RawSocketEvent>>[];

    try {
      final lanAddresses = await _getLanIpv4Addresses();
      for (final a in lanAddresses) {
        localIpsOut.add(a.address);
      }

      final bindTargets = <InternetAddress>[
        ...lanAddresses,
        InternetAddress.anyIPv4,
      ];

      for (final bindAddr in bindTargets) {
        try {
          final socket = await RawDatagramSocket.bind(
            bindAddr,
            0,
            reuseAddress: true,
          );
          socket.broadcastEnabled = true;
          socket.multicastHops = 4;
          sockets.add(socket);

          final sub = socket.listen((event) {
            if (event == RawSocketEvent.read) {
              final dg = socket.receive();
              if (dg == null) return;
              final msg = utf8.decode(dg.data, allowMalformed: true);
              final location = extractHeader(msg, 'LOCATION');
              if (location != null && location.isNotEmpty) {
                locations.add(location);
              }
            }
          }, onError: (Object err) {
            errorsOut.add('socket(${bindAddr.address}): $err');
          });
          subs.add(sub);
        } catch (e) {
          errorsOut.add('bind(${bindAddr.address}): $e');
        }
      }

      if (sockets.isNotEmpty) {
        void sendBatch() {
          final multicastTarget = InternetAddress(_ssdpAddress);
          for (final socket in sockets) {
            for (final st in _searchTargets) {
              final payload = 'M-SEARCH * HTTP/1.1\r\n'
                  'HOST: $_ssdpAddress:$_ssdpPort\r\n'
                  'MAN: "ssdp:discover"\r\n'
                  'MX: 3\r\n'
                  'ST: $st\r\n\r\n';
              try {
                socket.send(
                  utf8.encode(payload),
                  multicastTarget,
                  _ssdpPort,
                );
              } catch (_) {}
            }
          }
        }

        // Send 3 rounds staggered to overcome Wi-Fi UDP packet loss.
        sendBatch();
        final t1 = Timer(const Duration(milliseconds: 350), sendBatch);
        final t2 = Timer(const Duration(milliseconds: 850), sendBatch);

        await Future<void>.delayed(timeout);
        t1.cancel();
        t2.cancel();
      }
    } catch (e) {
      errorsOut.add('dart_ssdp: $e');
    } finally {
      for (final sub in subs) {
        await sub.cancel();
      }
      for (final s in sockets) {
        s.close();
      }
    }

    return locations;
  }

  Future<List<InternetAddress>> _getLanIpv4Addresses() async {
    final result = <InternetAddress>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      // Prefer Wi-Fi interfaces first, skip VPN/cellular virtual interfaces.
      interfaces.sort((a, b) {
        final aScore = _interfacePriority(a.name);
        final bScore = _interfacePriority(b.name);
        return aScore.compareTo(bScore);
      });

      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (_isVirtualOrCellularInterface(name)) continue;
        for (final addr in iface.addresses) {
          if (_isPrivateIpv4(addr.address)) {
            result.add(addr);
          }
        }
      }
    } catch (_) {}
    return result;
  }

  int _interfacePriority(String name) {
    final lower = name.toLowerCase();
    if (lower.startsWith('wlan') || lower.startsWith('en')) return 0;
    if (lower.startsWith('eth') || lower.startsWith('ap')) return 1;
    return 2;
  }

  bool _isVirtualOrCellularInterface(String lowerName) {
    return lowerName.startsWith('tun') ||
        lowerName.startsWith('utun') ||
        lowerName.startsWith('tap') ||
        lowerName.startsWith('ppp') ||
        lowerName.startsWith('rmnet') ||
        lowerName.startsWith('ccmni') ||
        lowerName.startsWith('pdp_ip') ||
        lowerName.startsWith('dummy');
  }

  bool _isPrivateIpv4(String ip) {
    return ip.startsWith('192.168.') ||
        ip.startsWith('10.') ||
        RegExp(r'^172\.(1[6-9]|2\d|3[0-1])\.').hasMatch(ip);
  }

  static String? extractHeader(String message, String headerName) {
    final lines = const LineSplitter().convert(message);
    final upperTarget = headerName.toUpperCase();
    for (final line in lines) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      final key = line.substring(0, idx).trim().toUpperCase();
      if (key == upperTarget) {
        final val = line.substring(idx + 1).trim();
        return val.isEmpty ? null : val;
      }
    }
    return null;
  }

  Future<CastDevice?> _fetchDeviceDescription(
    String locationUrl, {
    List<String>? errorsOut,
  }) async {
    try {
      final uri = Uri.parse(locationUrl);
      final resp = await http.get(uri).timeout(const Duration(seconds: 4));
      if (resp.statusCode != 200) {
        errorsOut?.add('desc(${uri.host}) HTTP ${resp.statusCode}');
        return null;
      }

      final xmlText = utf8.decode(resp.bodyBytes, allowMalformed: true);
      if (xmlText.trim().isEmpty) {
        errorsOut?.add('desc(${uri.host}) empty response');
        return null;
      }
      return parseDeviceDescriptionXml(xmlText, uri);
    } catch (e) {
      errorsOut?.add('desc($locationUrl): $e');
      return null;
    }
  }

  static CastDevice? parseDeviceDescriptionXml(String rawXml, Uri locationUri) {
    // Strip UTF-8 BOM and leading whitespace/control chars.
    var cleaned = rawXml.replaceFirst('\uFEFF', '').trimLeft();
    final firstBracket = cleaned.indexOf('<');
    if (firstBracket > 0) {
      cleaned = cleaned.substring(firstBracket);
    }
    if (cleaned.isEmpty) return null;

    final doc = XmlDocument.parse(cleaned);
    if (doc.rootElement.name.local != 'root' ||
        !doc.rootElement.childElements.any((e) => e.name.local == 'device')) {
      throw const FormatException('Not a UPnP device description');
    }

    final urlBaseStr = doc.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'URLBase')
        .firstOrNull
        ?.innerText
        .trim();

    Uri baseUri = locationUri;
    if (urlBaseStr != null && urlBaseStr.isNotEmpty) {
      final parsedBase = Uri.tryParse(urlBaseStr);
      if (parsedBase != null &&
          parsedBase.hasAuthority &&
          parsedBase.host != '127.0.0.1' &&
          parsedBase.host != 'localhost' &&
          parsedBase.host != '0.0.0.0') {
        baseUri = parsedBase;
      }
    }

    // Prefer matching the specific <device> node that owns AVTransport (handles nested deviceList).
    final deviceNodes = doc.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'device')
        .toList();

    XmlElement? matchedDevice;
    String? avTransportControlUrl;
    String? renderingControlUrl;

    for (final devNode in deviceNodes) {
      final serviceList = devNode.children
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'serviceList')
          .expand((sl) => sl.children.whereType<XmlElement>())
          .where((e) => e.name.local == 'service');

      String? localAv;
      String? localRc;
      for (final svc in serviceList) {
        final serviceType = svc.children
                .whereType<XmlElement>()
                .where((e) => e.name.local == 'serviceType')
                .firstOrNull
                ?.innerText
                .trim()
                .toLowerCase() ??
            '';
        final controlUrl = svc.children
                .whereType<XmlElement>()
                .where((e) => e.name.local == 'controlURL')
                .firstOrNull
                ?.innerText
                .trim() ??
            '';
        if (controlUrl.isEmpty) continue;

        final resolved = baseUri.resolve(controlUrl).toString();
        if (serviceType.contains('avtransport')) {
          localAv = resolved;
        } else if (serviceType.contains('renderingcontrol')) {
          localRc = resolved;
        }
      }

      if (localAv != null) {
        matchedDevice = devNode;
        avTransportControlUrl = localAv;
        renderingControlUrl = localRc;
        break;
      }
    }

    // Fallback: flat scan across all <service> elements.
    if (avTransportControlUrl == null) {
      final services = doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'service');
      for (final svc in services) {
        final serviceType = svc.descendants
                .whereType<XmlElement>()
                .where((e) => e.name.local == 'serviceType')
                .firstOrNull
                ?.innerText
                .trim()
                .toLowerCase() ??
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
        if (serviceType.contains('avtransport')) {
          avTransportControlUrl = resolved;
        } else if (serviceType.contains('renderingcontrol')) {
          renderingControlUrl = resolved;
        }
      }
    }

    if (avTransportControlUrl == null) return null;

    String? readDirectTag(XmlElement? parent, String tag) {
      if (parent == null) return null;
      return parent.children
          .whereType<XmlElement>()
          .where((e) => e.name.local == tag)
          .firstOrNull
          ?.innerText
          .trim();
    }

    final friendlyName = readDirectTag(matchedDevice, 'friendlyName') ??
        doc.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'friendlyName')
            .firstOrNull
            ?.innerText
            .trim() ??
        locationUri.host;

    final modelName = readDirectTag(matchedDevice, 'modelName') ??
        doc.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'modelName')
            .firstOrNull
            ?.innerText
            .trim();

    final udn = readDirectTag(matchedDevice, 'UDN') ??
        doc.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'UDN')
            .firstOrNull
            ?.innerText
            .trim() ??
        locationUri.toString();

    return CastDevice(
      id: udn,
      name: friendlyName.isEmpty ? locationUri.host : friendlyName,
      protocol: CastProtocol.dlna,
      host: locationUri.host,
      modelName: (modelName == null || modelName.isEmpty) ? null : modelName,
      locationUrl: locationUri.toString(),
      avTransportControlUrl: avTransportControlUrl,
      renderingControlUrl: renderingControlUrl,
    );
  }
}

class _NativeSsdpResult {
  const _NativeSsdpResult({
    this.locations = const [],
    this.lockAcquired = false,
    this.packetCount = 0,
    this.errors = const [],
  });

  final List<String> locations;
  final bool lockAcquired;
  final int packetCount;
  final List<String> errors;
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

  /// 部分渲染器 GetPositionInfo 的 TrackDuration 恒为 00:00:00，
  /// 但 GetMediaInfo 的 MediaDuration 是正确的，用它在时长缺失时兜底。
  Future<Duration> getMediaDuration(String controlUrl) async {
    const body = '''
<u:GetMediaInfo xmlns:u="$_avTransportUrn">
  <InstanceID>0</InstanceID>
</u:GetMediaInfo>''';
    final respXml = await _sendSoapAction(
      controlUrl: controlUrl,
      serviceUrn: _avTransportUrn,
      action: 'GetMediaInfo',
      bodyXml: body,
    );
    final doc = XmlDocument.parse(respXml);
    final raw = doc.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'MediaDuration')
            .firstOrNull
            ?.innerText
            .trim() ??
        '00:00:00';
    return _parseDuration(raw);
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
    return utf8.decode(resp.bodyBytes, allowMalformed: true);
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
