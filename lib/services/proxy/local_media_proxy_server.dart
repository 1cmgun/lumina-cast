import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import '../../models/cast_device.dart';
import '../../models/media_item.dart';
import '../../models/webdav_source.dart';
import '../webdav/webdav_client.dart';
import 'subtitle_converter.dart';

final localProxyProvider = Provider<LocalMediaProxyServer>((ref) {
  final server = LocalMediaProxyServer();
  ref.onDispose(() => server.stop());
  return server;
});

class RegisteredCastMedia {
  const RegisteredCastMedia({
    required this.token,
    required this.streamUrl,
    required this.hlsUrl,
    required this.subtitleUrls,
    required this.mimeType,
  });

  final String token;
  final String streamUrl;
  final String hlsUrl;
  final List<String> subtitleUrls;
  final String mimeType;
}

class _ByteRange {
  const _ByteRange(this.start, this.end);

  final int start;
  final int? end;
}

class _ProxySession {
  _ProxySession({
    required this.token,
    required this.source,
    required this.password,
    required this.media,
  });

  final String token;
  final WebDavSource source;
  final String password;
  final MediaItem media;

  Uri? cachedDirectUri;
  DateTime? cachedAt;
  String? hlsOutputDir;

  /// Connections this session opened towards the upstream WebDAV server.
  /// Tracked so [LocalMediaProxyServer.unregisterSession] can tear them down
  /// instead of leaving a request half-open after the player page is closed.
  final Set<HttpClient> upstreamClients = {};
}

class LocalMediaProxyServer {
  static const MethodChannel _transcodeChannel =
      MethodChannel('com.luminacast/transcode');

  HttpServer? _server;
  int _port = 0;
  final Map<String, _ProxySession> _sessions = {};
  final _uuid = const Uuid();
  final NetworkInfo _networkInfo = NetworkInfo();

  bool get isRunning => _server != null;
  int get port => _port;

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(
      InternetAddress.anyIPv4,
      0,
      shared: true,
    );
    _port = _server!.port;
    _server!.listen(
      _handleRequest,
      onError: (_) {},
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    _port = 0;
    _sessions.clear();
  }

  Future<String> getLocalLanIp() async {
    try {
      final wifiIp = await _networkInfo.getWifiIP();
      if (wifiIp != null && _isPrivateIpv4(wifiIp)) {
        return wifiIp;
      }
    } catch (_) {}

    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    interfaces.sort((a, b) {
      int score(String name) {
        final lower = name.toLowerCase();
        if (lower.startsWith('wlan') || lower.startsWith('en')) return 0;
        if (lower.startsWith('eth') || lower.startsWith('ap')) return 1;
        return 2;
      }

      return score(a.name).compareTo(score(b.name));
    });

    for (final iface in interfaces) {
      final lower = iface.name.toLowerCase();
      if (lower.startsWith('tun') ||
          lower.startsWith('utun') ||
          lower.startsWith('tap') ||
          lower.startsWith('ppp') ||
          lower.startsWith('rmnet') ||
          lower.startsWith('ccmni') ||
          lower.startsWith('pdp_ip')) {
        continue;
      }
      for (final addr in iface.addresses) {
        if (_isPrivateIpv4(addr.address)) {
          return addr.address;
        }
      }
    }
    return '127.0.0.1';
  }

  bool _isPrivateIpv4(String ip) {
    return ip.startsWith('192.168.') ||
        ip.startsWith('10.') ||
        RegExp(r'^172\.(1[6-9]|2\d|3[0-1])\.').hasMatch(ip);
  }

  /// Releases a token created by [registerMedia] and closes whatever upstream
  /// connection is still being held open for it.
  ///
  /// Leaving sessions behind keeps the upstream WebDAV transfer and its worker
  /// alive after the player page is gone, which is exactly what shows up as
  /// "sound keeps playing after I left". Sessions created by the cast path are
  /// released by the cast manager, so removing an unknown token is a no-op.
  void unregisterSession(String token) {
    final session = _sessions.remove(token);
    if (session == null) return;
    for (final client in session.upstreamClients) {
      try {
        client.close(force: true);
      } catch (_) {}
    }
    session.upstreamClients.clear();
  }

  Future<RegisteredCastMedia> registerMedia({
    required WebDavSource source,
    required String password,
    required MediaItem media,
  }) async {
    if (_server == null) {
      await start();
    }

    final token = _uuid.v4().replaceAll('-', '');
    _sessions[token] = _ProxySession(
      token: token,
      source: source,
      password: password,
      media: media,
    );

    final lanIp = await getLocalLanIp();
    final safeName = Uri.encodeComponent(media.fileName);
    final base = 'http://$lanIp:$_port';

    final subUrls = <String>[];
    for (var i = 0; i < media.subtitles.length; i++) {
      subUrls.add('$base/subtitle/$token/$i.vtt');
    }

    return RegisteredCastMedia(
      token: token,
      streamUrl: '$base/stream/$token/$safeName',
      hlsUrl: '$base/hls/$token/index.m3u8',
      subtitleUrls: subUrls,
      mimeType: AppConstants.mimeTypeForExt(media.extension),
    );
  }

  String chooseBestStreamUrl(
    RegisteredCastMedia registered,
    MediaItem item,
    CastStreamMode mode,
  ) {
    if (mode == CastStreamMode.hlsTranscode) {
      return registered.hlsUrl;
    }
    if (mode == CastStreamMode.directProxy) {
      return registered.streamUrl;
    }
    final isDirectPlayable =
        AppConstants.directPlayExtensions.contains(item.extension.toLowerCase());
    return isDirectPlayable ? registered.streamUrl : registered.streamUrl;
  }

  Future<void> _handleRequest(HttpRequest request) async {
    _applyCorsHeaders(request.response);

    if (request.method == 'OPTIONS') {
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
      return;
    }

    final segments = request.uri.pathSegments;
    if (segments.length < 2) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final route = segments[0];
    final token = segments[1];
    final session = _sessions[token];
    if (session == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    try {
      if (route == 'stream') {
        await _serveWebDavStream(request, session);
      } else if (route == 'subtitle' && segments.length >= 3) {
        await _serveSubtitle(request, session, segments[2]);
      } else if (route == 'hls' && segments.length >= 3) {
        await _serveHlsSegment(request, session, segments.sublist(2).join('/'));
      } else {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }
    } catch (e) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.write('Proxy error: $e');
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _serveWebDavStream(
    HttpRequest request,
    _ProxySession session,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    if (session.source.allowInsecureTls) {
      client.badCertificateCallback = (cert, host, port) => true;
    }
    session.upstreamClients.add(client);

    try {
      final davClient = WebDavClient(
        source: session.source,
        password: session.password,
      );
      final originUri = davClient.buildUri(session.media.remotePath);
      final authHeader = davClient.basicAuthHeader;
      davClient.close();

      final targetUri = _isCachedUriValid(session)
          ? session.cachedDirectUri!
          : originUri;

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      final upstreamResp = await _sendWithSafeRedirect(
        client: client,
        method: request.method == 'HEAD' ? 'HEAD' : 'GET',
        initialUri: targetUri,
        originHost: originUri.host,
        authHeader: authHeader,
        rangeHeader: rangeHeader,
        ifRangeHeader: request.headers.value(HttpHeaders.ifRangeHeader),
        session: session,
      );

      final response = request.response;
      final contentType =
          AppConstants.mimeTypeForExt(session.media.extension);
      response.headers.set(HttpHeaders.contentTypeHeader, contentType);
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

      final requestedRange = _parseByteRange(rangeHeader);
      final upstreamRange =
          upstreamResp.headers.value(HttpHeaders.contentRangeHeader);
      final total = upstreamResp.contentLength;

      // 上游本身支持 Range，直接透传 206。
      if (upstreamResp.statusCode == HttpStatus.partialContent) {
        response.statusCode = HttpStatus.partialContent;
        if (upstreamRange != null) {
          response.headers.set(HttpHeaders.contentRangeHeader, upstreamRange);
        }
        if (total >= 0) response.contentLength = total;
        if (request.method == 'HEAD') {
          await upstreamResp.drain<void>();
          await response.close();
        } else {
          await upstreamResp.pipe(response);
        }
        return;
      }

      // 上游忽略了 Range 而返回整段 200：代理必须自己切片。
      // 否则电视端 seek 后会从第 0 字节开始收数据，画面原地不动。
      if (upstreamResp.statusCode == HttpStatus.ok &&
          requestedRange != null &&
          requestedRange.start > 0 &&
          total > 0) {
        final start = requestedRange.start.clamp(0, total - 1).toInt();
        final end = (requestedRange.end ?? total - 1)
            .clamp(start, total - 1)
            .toInt();
        final length = end - start + 1;

        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$total',
        );
        response.contentLength = length;

        if (request.method == 'HEAD') {
          await upstreamResp.drain<void>();
          await response.close();
        } else {
          await response.addStream(_sliceStream(upstreamResp, start, length));
          await response.close();
        }
        return;
      }

      response.statusCode = upstreamResp.statusCode;
      if (upstreamRange != null) {
        response.headers.set(HttpHeaders.contentRangeHeader, upstreamRange);
      }
      if (total >= 0) response.contentLength = total;

      if (request.method == 'HEAD') {
        await upstreamResp.drain<void>();
        await response.close();
      } else {
        await upstreamResp.pipe(response);
      }
    } finally {
      session.upstreamClients.remove(client);
      client.close();
    }
  }

  _ByteRange? _parseByteRange(String? header) {
    if (header == null || header.isEmpty) return null;
    final match = RegExp(r'bytes\s*=\s*(\d+)\s*-\s*(\d*)', caseSensitive: false)
        .firstMatch(header);
    if (match == null) return null;
    final start = int.tryParse(match.group(1) ?? '');
    if (start == null) return null;
    final end = int.tryParse(match.group(2) ?? '');
    return _ByteRange(start, end);
  }

  /// 丢弃前 [skip] 字节，只转发 [take] 字节，用于在上游不支持 Range 时
  /// 由代理补齐 206 语义。
  Stream<List<int>> _sliceStream(
    Stream<List<int>> source,
    int skip,
    int take,
  ) async* {
    var skipped = 0;
    var sent = 0;
    await for (final chunk in source) {
      var data = chunk;
      if (skipped < skip) {
        final need = skip - skipped;
        if (data.length <= need) {
          skipped += data.length;
          continue;
        }
        data = data.sublist(need);
        skipped = skip;
      }
      final remain = take - sent;
      if (remain <= 0) break;
      if (data.length > remain) data = data.sublist(0, remain);
      sent += data.length;
      yield data;
      if (sent >= take) break;
    }
  }

  bool _isCachedUriValid(_ProxySession session) {
    if (session.cachedDirectUri == null || session.cachedAt == null) {
      return false;
    }
    return DateTime.now().difference(session.cachedAt!) <
        const Duration(minutes: 10);
  }

  /// Manually follows 301/302/307/308 redirects so we only send Basic Auth
  /// to the original WebDAV host and strip it for third-party CDN URLs.
  Future<HttpClientResponse> _sendWithSafeRedirect({
    required HttpClient client,
    required String method,
    required Uri initialUri,
    required String originHost,
    required String authHeader,
    String? rangeHeader,
    String? ifRangeHeader,
    required _ProxySession session,
  }) async {
    var currentUri = initialUri;
    for (var hop = 0; hop < 6; hop++) {
      final req = await client.openUrl(method, currentUri);
      req.followRedirects = false;

      if (currentUri.host == originHost) {
        req.headers.set(HttpHeaders.authorizationHeader, authHeader);
      }
      if (rangeHeader != null) {
        req.headers.set(HttpHeaders.rangeHeader, rangeHeader);
      }
      if (ifRangeHeader != null) {
        req.headers.set(HttpHeaders.ifRangeHeader, ifRangeHeader);
      }

      final resp = await req.close();
      final isRedirect = resp.statusCode == 301 ||
          resp.statusCode == 302 ||
          resp.statusCode == 303 ||
          resp.statusCode == 307 ||
          resp.statusCode == 308;

      if (!isRedirect) {
        if (hop > 0) {
          session.cachedDirectUri = currentUri;
          session.cachedAt = DateTime.now();
        }
        return resp;
      }

      final location = resp.headers.value(HttpHeaders.locationHeader);
      await resp.drain<void>();
      if (location == null || location.isEmpty) {
        throw HttpException('Redirect without Location header', uri: currentUri);
      }
      currentUri = currentUri.resolve(location);
    }
    throw HttpException('Too many redirects', uri: initialUri);
  }

  Future<void> _serveSubtitle(
    HttpRequest request,
    _ProxySession session,
    String fileName,
  ) async {
    final indexStr = fileName.split('.').first;
    final index = int.tryParse(indexStr);
    if (index == null ||
        index < 0 ||
        index >= session.media.subtitles.length) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final sub = session.media.subtitles[index];
    final davClient = WebDavClient(
      source: session.source,
      password: session.password,
    );
    try {
      final raw = await davClient.fetchTextFile(sub.remotePath);
      final vtt = SubtitleConverter.toWebVtt(raw, sub.extension);
      final bytes = utf8.encode(vtt);
      request.response.statusCode = HttpStatus.ok;
      request.response.headers
          .set(HttpHeaders.contentTypeHeader, 'text/vtt; charset=utf-8');
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    } finally {
      davClient.close();
    }
  }

  /// Serves HLS playlist/segments produced by native or FFmpeg remux worker.
  Future<void> _serveHlsSegment(
    HttpRequest request,
    _ProxySession session,
    String relativeFile,
  ) async {
    if (session.hlsOutputDir == null) {
      final tempDir = await getTemporaryDirectory();
      final outDir = p.join(tempDir.path, 'lumina_hls', session.token);
      await Directory(outDir).create(recursive: true);
      session.hlsOutputDir = outDir;

      final davClient = WebDavClient(
        source: session.source,
        password: session.password,
      );
      final sourceUrl = davClient.buildUri(session.media.remotePath).toString();
      final authHeader = davClient.basicAuthHeader;
      davClient.close();

      // Trigger native/FFmpeg remux task if implemented on platform side.
      try {
        await _transcodeChannel.invokeMethod('startHlsRemux', {
          'token': session.token,
          'sourceUrl': sourceUrl,
          'authHeader': authHeader,
          'outputDir': outDir,
        });
      } catch (_) {
        // Fallback: generate a single-variant master playlist pointing to direct stream
        final lanIp = await getLocalLanIp();
        final safeName = Uri.encodeComponent(session.media.fileName);
        final fallbackM3u8 = '''#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXTINF:10.0,
http://$lanIp:$_port/stream/${session.token}/$safeName
#EXT-X-ENDLIST
''';
        await File(p.join(outDir, 'index.m3u8')).writeAsString(fallbackM3u8);
      }
    }

    final file = File(p.join(session.hlsOutputDir!, relativeFile));
    if (!await file.exists()) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final ext = p.extension(relativeFile).replaceFirst('.', '');
    request.response.statusCode = HttpStatus.ok;
    request.response.headers.set(
      HttpHeaders.contentTypeHeader,
      AppConstants.mimeTypeForExt(ext),
    );
    await file.openRead().pipe(request.response);
  }

  void _applyCorsHeaders(HttpResponse response) {
    response.headers.set('Access-Control-Allow-Origin', '*');
    response.headers.set('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS');
    response.headers.set(
      'Access-Control-Allow-Headers',
      'Range, Content-Type, Origin, Accept',
    );
  }
}
