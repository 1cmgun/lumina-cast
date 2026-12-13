import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:xml/xml.dart';

import '../../core/constants.dart';
import '../../models/media_item.dart';
import '../../models/webdav_source.dart';

class WebDavException implements Exception {
  WebDavException(this.message, [this.statusCode]);
  final String message;
  final int? statusCode;

  @override
  String toString() =>
      statusCode != null ? 'WebDavException($statusCode): $message' : message;
}

class WebDavClient {
  WebDavClient({
    required this.source,
    required this.password,
  }) {
    _httpClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    if (source.allowInsecureTls) {
      _httpClient.badCertificateCallback = (cert, host, port) => true;
    }
  }

  final WebDavSource source;
  final String password;
  late final HttpClient _httpClient;

  String get basicAuthHeader {
    final token = base64Encode(utf8.encode('${source.username}:$password'));
    return 'Basic $token';
  }

  Uri buildUri(String remotePath) {
    final base = Uri.parse(source.normalizedBaseUrl);
    final baseSegments = base.pathSegments.where((s) => s.isNotEmpty).toList();
    final relSegments = remotePath
        .split('/')
        .where((s) => s.isNotEmpty)
        .map((s) {
          try {
            return Uri.decodeComponent(s);
          } catch (_) {
            return s;
          }
        })
        .toList();

    return base.replace(
      pathSegments: [...baseSegments, ...relSegments],
    );
  }

  Future<bool> testConnection() async {
    await listDirectory(source.normalizedRootPath);
    return true;
  }

  Future<List<WebDavEntry>> listDirectory(String remotePath) async {
    final normalized = remotePath.isEmpty ? '/' : remotePath;
    final uri = buildUri(normalized);

    final request = await _httpClient.openUrl('PROPFIND', uri);
    request.headers.set(HttpHeaders.authorizationHeader, basicAuthHeader);
    request.headers.set('Depth', '1');
    request.headers.set(HttpHeaders.contentTypeHeader, 'application/xml; charset=utf-8');
    const propfindBody = '''<?xml version="1.0" encoding="utf-8" ?>
<D:propfind xmlns:D="DAV:">
  <D:prop>
    <D:displayname/>
    <D:getcontentlength/>
    <D:getcontenttype/>
    <D:getlastmodified/>
    <D:resourcetype/>
  </D:prop>
</D:propfind>''';
    request.add(utf8.encode(propfindBody));

    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();

    if (response.statusCode != 207 && response.statusCode != 200) {
      throw WebDavException(
        'PROPFIND failed for $uri',
        response.statusCode,
      );
    }

    return _parsePropfindXml(body, normalized);
  }

  /// Recursively discovers all video files and matches adjacent subtitle files.
  Future<List<DiscoveredVideoFile>> scanVideosRecursively({
    String? startPath,
    int maxDepth = 6,
  }) async {
    final root = startPath ?? source.normalizedRootPath;
    final results = <DiscoveredVideoFile>[];

    Future<void> walk(String dirPath, int depth) async {
      if (depth > maxDepth) return;
      final entries = await listDirectory(dirPath);

      final videos = <WebDavEntry>[];
      final subtitles = <WebDavEntry>[];
      final nfoFiles = <WebDavEntry>[];

      for (final entry in entries) {
        if (entry.isDirectory) {
          await walk(entry.path, depth + 1);
        } else {
          final ext = entry.extension;
          if (AppConstants.videoExtensions.contains(ext)) {
            videos.add(entry);
          } else if (AppConstants.subtitleExtensions.contains(ext)) {
            subtitles.add(entry);
          } else if (ext == AppConstants.nfoExtension) {
            nfoFiles.add(entry);
          }
        }
      }

      for (final video in videos) {
        final matchedSubs = _matchSubtitlesForVideo(video, subtitles);
        results.add(
          DiscoveredVideoFile(
            video: video,
            subtitles: matchedSubs,
            nfoPath: _matchNfoForVideo(video, nfoFiles),
          ),
        );
      }
    }

    await walk(root, 0);
    return results;
  }

  Future<String> fetchTextFile(String remotePath) async {
    final uri = buildUri(remotePath);
    final req = await _httpClient.getUrl(uri);
    req.headers.set(HttpHeaders.authorizationHeader, basicAuthHeader);
    final resp = await req.close();
    if (resp.statusCode >= 400) {
      throw WebDavException('Failed to download $remotePath', resp.statusCode);
    }
    return resp.transform(utf8.decoder).join();
  }

  List<SubtitleTrackInfo> _matchSubtitlesForVideo(
    WebDavEntry video,
    List<WebDavEntry> subtitles,
  ) {
    final dotIdx = video.name.lastIndexOf('.');
    final baseName =
        (dotIdx == -1 ? video.name : video.name.substring(0, dotIdx))
            .toLowerCase();

    final matched = <SubtitleTrackInfo>[];
    for (final sub in subtitles) {
      final lowerName = sub.name.toLowerCase();
      if (lowerName.startsWith(baseName)) {
        final lang = _guessSubtitleLang(lowerName);
        matched.add(
          SubtitleTrackInfo(
            name: sub.name,
            remotePath: sub.path,
            extension: sub.extension,
            language: lang,
          ),
        );
      }
    }
    return matched;
  }

  String? _matchNfoForVideo(WebDavEntry video, List<WebDavEntry> nfoFiles) {
    if (nfoFiles.isEmpty) return null;
    final dotIdx = video.name.lastIndexOf('.');
    final baseName =
        (dotIdx == -1 ? video.name : video.name.substring(0, dotIdx))
            .toLowerCase();

    // Exact sidecar first (`Movie.2023.nfo`), then a folder-level `movie.nfo`.
    for (final nfo in nfoFiles) {
      final lower = nfo.name.toLowerCase();
      if (lower == '$baseName.nfo') return nfo.path;
    }
    for (final nfo in nfoFiles) {
      final lower = nfo.name.toLowerCase();
      if (lower == 'movie.nfo' || lower == 'tvshow.nfo') return nfo.path;
    }
    return null;
  }

  String _guessSubtitleLang(String name) {
    if (name.contains('.zh') ||
        name.contains('.chs') ||
        name.contains('.cht') ||
        name.contains('简体') ||
        name.contains('繁體')) {
      return 'zh';
    }
    if (name.contains('.en') || name.contains('.eng')) {
      return 'en';
    }
    if (name.contains('.jp') || name.contains('.ja')) {
      return 'ja';
    }
    return 'und';
  }

  List<WebDavEntry> _parsePropfindXml(String xmlStr, String requestedPath) {
    final doc = XmlDocument.parse(xmlStr);
    final baseUriPath = Uri.parse(source.normalizedBaseUrl).path;
    final cleanReqPath = _cleanPath(requestedPath);

    final responses = doc.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'response');

    final entries = <WebDavEntry>[];
    for (final resp in responses) {
      final hrefEl = resp.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'href')
          .firstOrNull;
      if (hrefEl == null) continue;

      final rawHref = hrefEl.innerText.trim();
      var decodedHrefPath = _extractPathFromHref(rawHref);
      if (baseUriPath.isNotEmpty &&
          baseUriPath != '/' &&
          decodedHrefPath.startsWith(baseUriPath)) {
        decodedHrefPath = decodedHrefPath.substring(baseUriPath.length);
      }
      final entryPath = _cleanPath(decodedHrefPath);

      // Skip the directory itself returned in Depth: 1
      if (entryPath == cleanReqPath) continue;

      final isDir = resp.descendants
          .whereType<XmlElement>()
          .any((e) => e.name.local == 'collection');

      final displayNameEl = resp.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'displayname')
          .firstOrNull;
      final sizeEl = resp.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'getcontentlength')
          .firstOrNull;
      final contentTypeEl = resp.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'getcontenttype')
          .firstOrNull;

      final fallbackName = entryPath
          .split('/')
          .where((s) => s.isNotEmpty)
          .lastOrNull ??
          entryPath;
      final name = (displayNameEl != null && displayNameEl.innerText.trim().isNotEmpty)
          ? displayNameEl.innerText.trim()
          : fallbackName;

      entries.add(
        WebDavEntry(
          name: name,
          path: entryPath,
          isDirectory: isDir,
          size: int.tryParse(sizeEl?.innerText.trim() ?? '') ?? 0,
          contentType: contentTypeEl?.innerText.trim(),
        ),
      );
    }

    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  String _extractPathFromHref(String rawHref) {
    try {
      final parsed = Uri.parse(rawHref);
      return Uri.decodeComponent(parsed.path);
    } catch (_) {
      return rawHref;
    }
  }

  String _cleanPath(String path) {
    var p = path.trim();
    if (!p.startsWith('/')) p = '/$p';
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    return p;
  }

  void close() {
    _httpClient.close();
  }
}

class DiscoveredVideoFile {
  const DiscoveredVideoFile({
    required this.video,
    required this.subtitles,
    this.nfoPath,
  });

  final WebDavEntry video;
  final List<SubtitleTrackInfo> subtitles;

  /// Remote path of a sibling `.nfo` file, when the library ships one.
  final String? nfoPath;
}
