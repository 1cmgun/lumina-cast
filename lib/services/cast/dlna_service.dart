import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../../core/constants.dart';
import '../../models/cast_device.dart';

class DlnaPositionInfo {
  const DlnaPositionInfo({
    required this.position,
    required this.duration,
  });

  final Duration position;
  final Duration duration;
}

/// What one discovered description URL actually returned, kept so the
/// in-app diagnostics sheet can show the raw answer of every device.
///
/// Without this, "描述读取失败 / 无播放服务" only tells the user a count;
/// seeing the device's own service list is what makes a screenshot enough
/// to diagnose a receiver without touching its network.
class DlnaDescriptionProbe {
  const DlnaDescriptionProbe({
    required this.location,
    this.device,
    this.error,
    this.friendlyName,
    this.deviceType,
    this.services = const [],
    this.rawSnippet = '',
  });

  final String location;
  final CastDevice? device;
  final String? error;
  final String? friendlyName;
  final String? deviceType;

  /// `serviceType -> controlURL` pairs exactly as written in the XML.
  final List<String> services;
  final String rawSnippet;

  bool get ok => device != null;
}

/// Filled by [SsdpDiscoveryService.parseDeviceDescriptionXml] even when the
/// description is rejected (no AVTransport), so the probe can still show what
/// the device advertises.
class DescriptionInfo {
  String? friendlyName;
  String? deviceType;
  final List<String> services = <String>[];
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
    this.unicastPackets = 0,
    this.unicastDisabled = true,
    this.errors = const [],
    this.probes = const [],
  });

  final List<CastDevice> devices;
  final List<String> localIps;
  final int rawLocationsCount;
  final int nativePacketCount;
  final bool lockAcquired;
  final int descriptionFailures;
  final int nonRendererDescriptions;
  final int unicastPackets;

  /// 单播扫描是否被跳过（iOS、已发现设备或未拿到局域网 IP 时为 true）。
  final bool unicastDisabled;
  final List<String> errors;

  /// 每个描述地址的读取结果（含原始服务列表与 XML 片段），供「描述详情」展示。
  final List<DlnaDescriptionProbe> probes;

  String toSummaryString() {
    final ipText = localIps.isEmpty ? '无局域网IP' : localIps.join(', ');
    final lockText = Platform.isAndroid
        ? (lockAcquired ? '组播锁:已开启' : '组播锁:未开启')
        : 'iOS组播';
    final unicastText =
        unicastDisabled ? '' : ' · 单播: $unicastPackets';
    final packets = Platform.isAndroid
        ? ' · 原生应答/通告: $nativePacketCount$unicastText'
        : unicastText;
    return '本机: $ipText · $lockText$packets · 描述地址: $rawLocationsCount'
        ' · 描述读取失败: $descriptionFailures · 无播放服务: $nonRendererDescriptions'
        ' · 渲染器: ${devices.length} · v${AppConstants.appVersion}';
  }

  /// 扫描结果的一句话诊断，让用户不接电脑也能看出卡在哪一步。
  /// 与 toSummaryString 的区别：这里把"收到几个应答/解析出什么"讲清楚。
  String describeOutcome() {
    if (devices.isNotEmpty) {
      return '发现 ${devices.length} 台：${devices.map((d) => d.name).join('、')}';
    }
    if (localIps.isEmpty) {
      return '未拿到局域网 IP：请确认已连上 Wi-Fi（部分系统需在设置中开启"本地网络")';
    }
    if (rawLocationsCount == 0) {
      return '局域网内没有设备响应 SSDP 搜索：多因手机与接收端不在同一网段，'
          '或路由器开启了 AP 隔离 / 访客网络';
    }
    if (descriptionFailures > 0 && nonRendererDescriptions == 0) {
      // 区分「地址本身坏了」和「地址没错但读不到」：前者多是设备在 LOCATION
      // 里塞了不可见字符或缺 http://，把提示写得准确一点，免得用户去查端口。
      final badUrls = errors.where((e) => e.contains('地址无法解析')).length;
      if (badUrls > 0 && badUrls >= descriptionFailures) {
        return '收到 $rawLocationsCount 个设备描述地址，但地址格式异常无法解析'
            '（设备返回的 LOCATION 带不可见字符或缺少 http://）';
      }
      return '收到 $rawLocationsCount 个设备描述地址，但全部读取失败（端口被拦或需要鉴权）';
    }
    if (nonRendererDescriptions > 0) {
      return '收到 $rawLocationsCount 个设备描述，但都没有 AVTransport 播放服务'
          '（可能是投屏器只广播了自己的其它服务）';
    }
    return '已发现设备但被过滤掉了';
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

  /// Characters that show up inside SSDP `LOCATION` values on some TVs and
  /// cast dongles but never belong in a URL: BOM, zero-width space/joiners,
  /// NBSP, full-width space, soft hyphen and control characters. They are
  /// invisible in logs, yet `Uri.parse` rejects the address with
  /// "Scheme not starting with alphabetic character", which made every
  /// discovered device unreadable.
  static final RegExp _junkChars = RegExp(
    r'[\u0000-\u001F\u007F-\u009F\u00A0\u00AD\u1680\u2000-\u200F'
    r'\u2028-\u202F\u205F\u2060\u3000\uFEFF\uFFFD]',
  );

  /// Cleans a raw `LOCATION` value and makes sure it carries a scheme.
  ///
  /// Besides stripping invisible characters, anything before the first
  /// `http://` / `https://` is dropped: some receivers prefix the header
  /// value with arbitrary bytes (which decode to U+FFFD or stray letters),
  /// and any such prefix makes the whole address unusable.
  static String sanitizeLocationUrl(String raw) {
    var s = raw.replaceAll(_junkChars, '').trim();
    if (s.isEmpty) return '';
    final lower = s.toLowerCase();
    final http = lower.indexOf('http://');
    final https = lower.indexOf('https://');
    int start = -1;
    if (http >= 0 && https >= 0) {
      start = http < https ? http : https;
    } else if (http >= 0) {
      start = http;
    } else if (https >= 0) {
      start = https;
    }
    if (start > 0) {
      s = s.substring(start).trim();
    }
    if (start < 0 && !s.contains('://')) {
      // 没有 scheme：可能是 host:port/path 或 //host/path
      return s.startsWith('//') ? 'http:$s' : 'http://$s';
    }
    return s;
  }

  /// Escapes non-printable characters so a bad address is readable in the
  /// diagnostics list instead of looking fine and failing mysteriously.
  static String escapeForDiagnostics(String raw) {
    final out = StringBuffer();
    for (final rune in raw.runes) {
      if (rune < 0x20 || rune == 0x7F || rune > 0x7E) {
        out.write('\\u');
        out.write(rune.toRadixString(16).toUpperCase().padLeft(4, '0'));
      } else {
        out.writeCharCode(rune);
      }
    }
    return out.toString();
  }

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

    // 组播收不到时再补一轮单播：极光快投等投屏器常常不回 239.255.255.250 组播，
    // 但会回发给自己的单播 M-SEARCH。放在组播之后串行执行，避免抢包。
    // 只有组播已经扫到设备时不跑，省掉一次 254 个 IP 的发包。
    //
    // 单播包里带着 MAN: "ssdp:discover"，按 UPnP 规范设备应当回复；
    // 但注意 254 个包可能触发个别路由器的广播风暴保护，所以这里先发 32 个一批。
    final needUnicast = Platform.isAndroid && locations.isEmpty;
    final unicast = needUnicast
        ? await _discoverViaUnicast(timeout: timeout, errorsOut: errors)
        : const _UnicastSsdpResult(disabled: true);
    locations.addAll(unicast.locations);
    nativePacketCount = nativeResult.packetCount;
    final unicastPackets = unicast.packetCount;
    if (Platform.isAndroid) {
      lockAcquired = nativeResult.lockAcquired;
    }
    errors.addAll(nativeResult.errors);

    final devices = <CastDevice>[];
    final seenIds = <String>{};
    final descriptionErrors = <String>[];
    final probes = <DlnaDescriptionProbe>[];
    var withPlaybackService = 0;

    final probed = await Future.wait(
      locations.map((loc) async {
        final probe = await _fetchDescriptionProbe(loc, errorsOut: descriptionErrors);
        return probe;
      }),
    );
    for (final probe in probed) {
      probes.add(probe);
      final dev = probe.device;
      if (dev == null) continue;
      withPlaybackService++;
      if (seenIds.add(dev.id)) devices.add(dev);
    }
    errors.addAll(descriptionErrors);

    return DlnaDiscoveryReport(
      descriptionFailures: descriptionErrors.length,
      nonRendererDescriptions: locations.length - descriptionErrors.length - withPlaybackService,
      devices: devices,
      localIps: localIps,
      rawLocationsCount: locations.length,
      nativePacketCount: nativePacketCount,
      unicastPackets: unicastPackets,
      unicastDisabled: unicast.disabled,
      lockAcquired: lockAcquired,
      errors: errors,
      probes: probes,
    );
  }

  Future<CastDevice?> probeLocationUrl(String rawUrl) async {
    final trimmed = sanitizeLocationUrl(rawUrl);
    if (trimmed.isEmpty) return null;
    return _fetchDeviceDescription(trimmed);
  }

  /// 手动添加的设备地址是 host:port（不是 description.xml 完整 URL）时，
  /// 先走原生的单播 M-SEARCH 把 LOCATION 探出来，再读设备描述。
  Future<CastDevice?> probeHostByUnicast(String rawHost) async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _nativeSsdpChannel.invokeMapMethod<dynamic, dynamic>(
        'probeLocation',
        {'url': rawHost},
      );
      if (raw == null) return null;
      final locs = (raw['locations'] as List<dynamic>? ?? const [])
          .map((e) => sanitizeLocationUrl(e.toString()))
          .where((e) => e.isNotEmpty)
          .toList();
      for (final loc in locs) {
        final dev = await _fetchDeviceDescription(loc);
        if (dev != null) return dev;
      }
      return null;
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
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
          .map((e) => sanitizeLocationUrl(e.toString()))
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
                final cleaned = sanitizeLocationUrl(location);
                if (cleaned.isNotEmpty) locations.add(cleaned);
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

  /// 单播 SSDP：把 M-SEARCH 直接发给本网段每台主机，而不是只发组播。
  /// 极光快投（腾讯投屏器）等设备对 239.255.255.250 组播常常静默，
  /// 但会应答发给自己的单播 M-SEARCH，这是最直接有效的兜底。
  Future<_UnicastSsdpResult> _discoverViaUnicast({
    required Duration timeout,
    required List<String> errorsOut,
  }) async {
    final locations = <String>{};
    final sockets = <RawDatagramSocket>[];
    var packets = 0;

    try {
      final lan = await _getLanIpv4Addresses();
      if (lan.isEmpty) return const _UnicastSsdpResult();

      // 每个网卡只扫它自己所在 /24 里的 1..254，避免跨网段乱发。
      final targets = <String>{};
      for (final addr in lan) {
        final parts = addr.address.split('.');
        if (parts.length != 4) continue;
        final prefix = '${parts[0]}.${parts[1]}.${parts[2]}.';
        for (var host = 1; host <= 254; host++) {
          final ip = '$prefix$host';
          if (ip == addr.address) continue;
          targets.add(ip);
        }
      }
      if (targets.isEmpty) return const _UnicastSsdpResult();

      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;
      sockets.add(socket);

      final sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket.receive();
        if (dg == null) return;
        final msg = utf8.decode(dg.data, allowMalformed: true);
        final location = extractHeader(msg, 'LOCATION');
        if (location != null && location.isNotEmpty) {
          packets++;
          final cleaned = sanitizeLocationUrl(location);
          if (cleaned.isNotEmpty) locations.add(cleaned);
        }
      }, onError: (Object err) {
        errorsOut.add('unicast: $err');
      });

      const searchTarget = 'urn:schemas-upnp-org:device:MediaRenderer:1';
      final payload = utf8.encode('M-SEARCH * HTTP/1.1\r\n'
          'HOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 1\r\n'
          'ST: $searchTarget\r\n\r\n');

      // 一次把 254 个包全发出去可能触发部分路由器/投屏器的包处理限流，
      // 这里按 32 个一批、批间 30ms 节流，约 250ms 发完整个网段。
      final ips = targets.toList();
      for (var i = 0; i < ips.length; i++) {
        try {
          socket.send(payload, InternetAddress(ips[i]), _ssdpPort);
        } catch (_) {}
        if (i % 32 == 31) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
      }

      // 等待应答：单播应答通常几十毫秒内到，2.5s 足够覆盖慢一点的投屏器。
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      await sub.cancel();
    } catch (e) {
      errorsOut.add('unicast_ssdp: $e');
    } finally {
      for (final s in sockets) {
        s.close();
      }
    }

    return _UnicastSsdpResult(locations: locations, packetCount: packets);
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
    final probe = await _fetchDescriptionProbe(locationUrl, errorsOut: errorsOut);
    return probe.device;
  }

  /// Reads one description URL and keeps everything the device answered
  /// (friendlyName / deviceType / raw service list / escaped XML snippet),
  /// so the diagnostics sheet can show what actually came back instead of
  /// only a failure count.
  Future<DlnaDescriptionProbe> _fetchDescriptionProbe(
    String locationUrl, {
    List<String>? errorsOut,
  }) async {
    final cleaned = sanitizeLocationUrl(locationUrl);
    final uri = cleaned.isEmpty ? null : Uri.tryParse(cleaned);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      final err = 'desc(${escapeForDiagnostics(locationUrl)}) 地址无法解析';
      errorsOut?.add(err);
      return DlnaDescriptionProbe(location: locationUrl, error: err);
    }
    final String xmlText;
    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 4));
      if (resp.statusCode != 200) {
        final err = 'desc(${uri.host}) HTTP ${resp.statusCode}';
        errorsOut?.add(err);
        return DlnaDescriptionProbe(
          location: cleaned,
          error: err,
          rawSnippet: _visibleSnippet(
            utf8.decode(resp.bodyBytes, allowMalformed: true),
          ),
        );
      }
      xmlText = utf8.decode(resp.bodyBytes, allowMalformed: true);
      if (xmlText.trim().isEmpty) {
        final err = 'desc(${uri.host}) empty response';
        errorsOut?.add(err);
        return DlnaDescriptionProbe(location: cleaned, error: err);
      }
    } catch (e) {
      final err = 'desc($cleaned): $e';
      errorsOut?.add(err);
      return DlnaDescriptionProbe(location: cleaned, error: err);
    }

    final snippet = _visibleSnippet(xmlText);
    final info = DescriptionInfo();
    try {
      final dev = parseDeviceDescriptionXml(xmlText, uri, infoOut: info);
      if (dev == null) {
        // 没有 AVTransport：不算读取失败（由 nonRendererDescriptions 统计），
        // 但探针仍记下设备自己声明的服务，方便判断它到底是不是渲染器。
        return DlnaDescriptionProbe(
          location: cleaned,
          error: 'desc(${uri.host}) 描述里没有 AVTransport 播放服务',
          friendlyName: info.friendlyName,
          deviceType: info.deviceType,
          services: info.services,
          rawSnippet: snippet,
        );
      }
      return DlnaDescriptionProbe(
        location: cleaned,
        device: dev,
        friendlyName: info.friendlyName,
        deviceType: info.deviceType,
        services: info.services,
        rawSnippet: snippet,
      );
    } on FormatException catch (e) {
      final err = 'desc(${uri.host}) 描述解析失败: ${e.message}';
      errorsOut?.add(err);
      return DlnaDescriptionProbe(
        location: cleaned,
        error: err,
        friendlyName: info.friendlyName,
        deviceType: info.deviceType,
        services: info.services,
        rawSnippet: snippet,
      );
    } catch (e) {
      final err = 'desc(${uri.host}) 描述解析失败: $e';
      errorsOut?.add(err);
      return DlnaDescriptionProbe(
        location: cleaned,
        error: err,
        friendlyName: info.friendlyName,
        deviceType: info.deviceType,
        services: info.services,
        rawSnippet: snippet,
      );
    }
  }

  /// Keeps a description readable in a screenshot: printable characters
  /// (including Chinese) stay as-is, invisible / control chars are turned
  /// into `\uXXXX` escapes, and the text is truncated to a sane length.
  static String _visibleSnippet(String raw, {int max = 1800}) {
    final out = StringBuffer();
    for (final rune in raw.runes) {
      if (_junkChars.hasMatch(String.fromCharCode(rune))) {
        out.write('\\u');
        out.write(rune.toRadixString(16).toUpperCase().padLeft(4, '0'));
      } else {
        out.writeCharCode(rune);
      }
      if (out.length >= max) {
        out.write('…');
        break;
      }
    }
    return out.toString().trim();
  }

  /// Resolves a `<controlURL>` value from a device description against the
  /// description's own URL.
  ///
  /// Some receivers (e.g. 极光快投) write the control URL without a scheme,
  /// like `192.168.123.174:49152/avtransport/control`. `Uri.resolve` then
  /// throws "Scheme not starting with alphabetic character (at character 1)",
  /// which used to abort parsing of the whole description so the device was
  /// reported as unreadable. Returns null when the value cannot be turned
  /// into an absolute http(s) URL.
  static String? resolveControlUrl(Uri base, String raw) {
    final s = raw.replaceAll(_junkChars, '').trim();
    if (s.isEmpty) return null;
    final lower = s.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      final u = Uri.tryParse(s);
      return (u != null && u.host.isNotEmpty) ? u.toString() : null;
    }
    if (s.startsWith('//')) {
      final u = Uri.tryParse('${base.scheme}:$s');
      return (u != null && u.host.isNotEmpty) ? u.toString() : null;
    }
    // `host:port/path` or `host:port` written without a scheme.
    if (RegExp(r'^[A-Za-z0-9.\-\[\]:]+:\d+(/.*)?$').hasMatch(s)) {
      final u = Uri.tryParse('http://$s');
      return (u != null && u.host.isNotEmpty) ? u.toString() : null;
    }
    // Relative path: resolve by hand instead of `base.resolve(s)`.
    // `Uri.resolve` treats any `xxx:` prefix as a scheme and throws
    // "Scheme not starting with alphabetic character" for values like
    // `_urn:schemas-upnp-org:service:AVTransport_control` — which is
    // exactly what 极光快投 / HappyCast writes as its AVTransport
    // controlURL. Joining against the description URL's directory keeps
    // the colon in the path, where it is perfectly legal.
    final basePath = base.path;
    final lastSlash = basePath.lastIndexOf('/');
    final dir = lastSlash >= 0 ? basePath.substring(0, lastSlash + 1) : '/';
    var rel = s.startsWith('/') ? s : '$dir$s';
    if (!rel.startsWith('/')) rel = '/$rel';
    final joined = Uri.tryParse('${base.scheme}://${base.authority}$rel');
    if (joined == null || joined.host.isEmpty) return null;
    return joined.toString();
  }

  static CastDevice? parseDeviceDescriptionXml(
    String rawXml,
    Uri locationUri, {
    DescriptionInfo? infoOut,
  }) {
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

    // 先把设备自己声明的身份和服务原样记录下来：即便后面判定"没有 AVTransport"
    // 而返回 null，诊断面板也能看到它到底广播了哪些服务。
    if (infoOut != null) {
      String firstText(String tag) {
        for (final e in doc.descendants.whereType<XmlElement>()) {
          if (e.name.local == tag) {
            final t = e.innerText.trim();
            if (t.isNotEmpty) return t;
          }
        }
        return '';
      }

      final fn = firstText('friendlyName');
      final dt = firstText('deviceType');
      infoOut.friendlyName = fn.isEmpty ? null : fn;
      infoOut.deviceType = dt.isEmpty ? null : dt;
      for (final svc in doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'service')) {
        String childText(String tag) {
          final t = svc.children
                  .whereType<XmlElement>()
                  .where((e) => e.name.local == tag)
                  .firstOrNull
                  ?.innerText
                  .trim() ??
              '';
          return t;
        }

        final type = childText('serviceType');
        final url = childText('controlURL');
        if (type.isEmpty && url.isEmpty) continue;
        infoOut.services.add(
          '${type.isEmpty ? '(无 serviceType)' : type} -> '
          '${url.isEmpty ? '(无 controlURL)' : url}',
        );
      }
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

        final resolved = resolveControlUrl(baseUri, controlUrl);
        if (resolved == null) continue;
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
        final resolved = resolveControlUrl(baseUri, controlUrl);
        if (resolved == null) continue;
        if (serviceType.contains('avtransport')) {
          avTransportControlUrl = resolved;
        } else if (serviceType.contains('renderingcontrol')) {
          renderingControlUrl = resolved;
        }
      }
    }

    if (avTransportControlUrl == null) {
      // 有些投屏器把 AVTransport 放在 <deviceList> 之外、或 serviceType 写成
      // "AVTransport" 简写，上面两轮（按 <device> 匹配 / 平铺 service）都会漏掉。
      // 这里做最后一次宽松扫描：任何含 avtransport 的 controlURL 都收。
      final loose = doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'service');
      for (final svc in loose) {
        final text = svc.innerText.toLowerCase();
        if (!text.contains('avtransport')) continue;
        final controlUrl = svc.descendants
                .whereType<XmlElement>()
                .where((e) => e.name.local == 'controlURL')
                .firstOrNull
                ?.innerText
                .trim() ??
            '';
        if (controlUrl.isEmpty) continue;
        final resolved = resolveControlUrl(baseUri, controlUrl);
        if (resolved == null) continue;
        avTransportControlUrl = resolved;
        break;
      }
    }

    // 宽松回退：部分投屏器把 AVTransport 的 service 写成非标准 form，
    // 导致上面几轮都漏掉。这里只对「描述里带渲染器 / 播放服务线索」的设备
    // 做最后一次兜底，避免把 ContentDirectory 这类纯媒体服务器误当成可投屏
    // 的渲染器（旧测试 `does not list a UPnP media server without
    // AVTransport` 守护的正是这一点）。
    if (avTransportControlUrl == null) {
      final descText = doc.descendants
          .whereType<XmlElement>()
          .where((e) =>
              e.name.local == 'serviceType' || e.name.local == 'deviceType')
          .map((e) => e.innerText.toLowerCase())
          .join(' ');
      final looksLikeRenderer = descText.contains('mediarenderer') ||
          descText.contains('avtransport') ||
          descText.contains('renderingcontrol');
      if (looksLikeRenderer) {
        final loose = doc.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'controlURL')
            .firstOrNull
            ?.innerText
            .trim();
        if (loose != null && loose.isNotEmpty) {
          avTransportControlUrl = resolveControlUrl(baseUri, loose);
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
    if (infoOut != null && friendlyName.isNotEmpty) {
      infoOut.friendlyName = friendlyName;
    }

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

class _UnicastSsdpResult {
  const _UnicastSsdpResult({
    this.locations = const {},
    this.packetCount = 0,
    this.disabled = false,
  });

  /// 单播命中的设备描述地址（来自应答包里的 LOCATION 头）。
  final Set<String> locations;
  final int packetCount;

  /// 平台/网络不支持或被跳过。
  final bool disabled;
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
