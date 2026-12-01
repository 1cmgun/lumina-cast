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

  Future<int> syncSource(WebDavSource source) async {
    final syncSvc = ref.read(librarySyncServiceProvider);
    ref.read(syncStatusProvider.notifier).state = '正在连接 ${source.name}...';
    try {
      final count = await syncSvc.syncSource(
        source,
        onProgress: (msg) {
          ref.read(syncStatusProvider.notifier).state = msg;
        },
      );
      ref.invalidate(mediaItemsProvider);
      return count;
    } finally {
      ref.read(syncStatusProvider.notifier).state = null;
    }
  }

  Future<void> syncAllSources() async {
    final sources = await future;
    for (final s in sources) {
      await syncSource(s);
    }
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
}
