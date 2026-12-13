import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/media_item.dart';
import '../models/webdav_source.dart';
import '../services/scraper/tmdb_service.dart';
import '../services/storage/database_service.dart';
import '../services/webdav/webdav_client.dart';

final sourcesProvider =
    AsyncNotifierProvider<SourcesNotifier, List<WebDavSource>>(
  SourcesNotifier.new,
);

final mediaItemsProvider =
    AsyncNotifierProvider<MediaItemsNotifier, List<MediaItem>>(
  MediaItemsNotifier.new,
);

final syncStatusProvider = StateProvider<String?>((ref) => null);

/// Last scan result, kept so the settings screen can show what failed.
final syncReportProvider = StateProvider<SyncReport?>((ref) => null);

class SourcesNotifier extends AsyncNotifier<List<WebDavSource>> {
  final _uuid = const Uuid();

  @override
  Future<List<WebDavSource>> build() async {
    return ref.read(databaseServiceProvider).getWebDavSources();
  }

  Future<WebDavSource> addOrUpdateSource({
    String? id,
    required String name,
    required String baseUrl,
    required String username,
    required String password,
    String rootPath = '/',
    bool allowInsecureTls = false,
  }) async {
    final source = WebDavSource(
      id: id ?? _uuid.v4(),
      name: name.trim(),
      baseUrl: baseUrl.trim(),
      username: username.trim(),
      rootPath: rootPath.trim().isEmpty ? '/' : rootPath.trim(),
      allowInsecureTls: allowInsecureTls,
    );

    final client = WebDavClient(source: source, password: password);
    try {
      await client.testConnection();
    } finally {
      client.close();
    }

    await ref.read(databaseServiceProvider).upsertWebDavSource(source, password);
    ref.invalidateSelf();
    await future;
    return source;
  }

  Future<void> deleteSource(String id) async {
    await ref.read(databaseServiceProvider).deleteWebDavSource(id);
    ref.invalidateSelf();
    ref.invalidate(mediaItemsProvider);
  }

  Future<SyncReport> syncSource(
    WebDavSource source, {
    bool forceRefresh = false,
  }) async {
    final syncSvc = ref.read(librarySyncServiceProvider);
    ref.read(syncStatusProvider.notifier).state = '正在连接 ${source.name}...';
    try {
      final report = await syncSvc.syncSource(
        source,
        forceRefresh: forceRefresh,
        onProgress: (msg) {
          ref.read(syncStatusProvider.notifier).state = msg;
        },
      );
      ref.read(syncReportProvider.notifier).state = report;
      ref.invalidate(mediaItemsProvider);
      return report;
    } finally {
      ref.read(syncStatusProvider.notifier).state = null;
    }
  }

  Future<SyncReport> syncAllSources({bool forceRefresh = false}) async {
    final sources = await future;
    var merged = const SyncReport();
    for (final s in sources) {
      final report = await syncSource(s, forceRefresh: forceRefresh);
      merged = merged.merge(report);
    }
    ref.read(syncReportProvider.notifier).state = merged;
    return merged;
  }
}

class MediaItemsNotifier extends AsyncNotifier<List<MediaItem>> {
  @override
  Future<List<MediaItem>> build() async {
    return ref.read(databaseServiceProvider).getAllMediaItems();
  }

  Future<void> refresh() async {
    ref.invalidateSelf();
    await future;
  }

  /// Applies a candidate the user picked by hand and locks it against rescans.
  Future<MediaItem> applyManualMatch(
    MediaItem item,
    TmdbCandidate candidate,
  ) async {
    final tmdb = ref.read(tmdbServiceProvider);
    final matched = await tmdb.applyCandidate(
      item,
      candidate,
      confidence: 1,
      locked: true,
    );
    await ref.read(databaseServiceProvider).saveMatchedMetadata(matched);
    await refresh();
    return matched;
  }

  /// Searches TMDB for the manual match screen.
  Future<List<TmdbCandidate>> search(
    String query, {
    String? kind,
    int? year,
  }) {
    return ref.read(tmdbServiceProvider).searchCandidates(
          query: query,
          kind: kind,
          year: year,
        );
  }
}
