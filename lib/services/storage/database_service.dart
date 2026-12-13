import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../core/constants.dart';
import '../../models/media_item.dart';
import '../../models/webdav_source.dart';
import '../scraper/metadata_source.dart';

final databaseServiceProvider = Provider<DatabaseService>((ref) {
  return DatabaseService();
});

/// Current schema version. v2 adds rich TMDB metadata, manual match locking and
/// a persistent scrape cache; v3 adds the metadata source columns so Bangumi
/// matches can be stored next to TMDB ones.
const int _schemaVersion = 3;

class DatabaseService {
  Database? _db;
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();

  Future<Database> get database async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    final fullPath = p.join(dbPath, 'lumina_cast.db');
    _db = await openDatabase(
      fullPath,
      version: _schemaVersion,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE webdav_sources (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            base_url TEXT NOT NULL,
            username TEXT NOT NULL,
            root_path TEXT NOT NULL,
            allow_insecure_tls INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE media_items (
            id TEXT PRIMARY KEY,
            source_id TEXT NOT NULL,
            remote_path TEXT NOT NULL,
            file_name TEXT NOT NULL,
            extension TEXT NOT NULL,
            file_size INTEGER NOT NULL DEFAULT 0,
            media_type TEXT NOT NULL DEFAULT 'unknown',
            title TEXT,
            series_name TEXT,
            original_title TEXT,
            year INTEGER,
            season_number INTEGER,
            episode_number INTEGER,
            episode_end_number INTEGER,
            tmdb_id INTEGER,
            tmdb_kind TEXT,
            metadata_source TEXT,
            metadata_source_id TEXT,
            overview TEXT,
            tagline TEXT,
            poster_url TEXT,
            backdrop_url TEXT,
            episode_still_url TEXT,
            season_poster_url TEXT,
            rating REAL,
            genres_json TEXT,
            cast_json TEXT,
            country TEXT,
            runtime_minutes INTEGER,
            total_episodes INTEGER,
            air_status TEXT,
            match_confidence REAL,
            match_locked INTEGER NOT NULL DEFAULT 0,
            scraped INTEGER NOT NULL DEFAULT 0,
            subtitles_json TEXT,
            updated_at INTEGER NOT NULL,
            UNIQUE(source_id, remote_path)
          )
        ''');

        await db.execute('''
          CREATE TABLE watch_progress (
            media_id TEXT PRIMARY KEY,
            position_ms INTEGER NOT NULL DEFAULT 0,
            duration_ms INTEGER NOT NULL DEFAULT 0,
            last_watched_at INTEGER NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE scrape_cache (
            cache_key TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            updated_at INTEGER NOT NULL
          )
        ''');

        await db.execute(
            'CREATE INDEX idx_media_source ON media_items(source_id);');
        await db.execute(
            'CREATE INDEX idx_media_type ON media_items(media_type);');
        await db.execute(
            'CREATE INDEX idx_progress_watched ON watch_progress(last_watched_at DESC);');
        await db.execute(
            'CREATE INDEX idx_cache_updated ON scrape_cache(updated_at DESC);');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _addColumn(db, 'media_items', 'original_title', 'TEXT');
          await _addColumn(db, 'media_items', 'episode_end_number', 'INTEGER');
          await _addColumn(db, 'media_items', 'tmdb_kind', 'TEXT');
          await _addColumn(db, 'media_items', 'tagline', 'TEXT');
          await _addColumn(db, 'media_items', 'episode_still_url', 'TEXT');
          await _addColumn(db, 'media_items', 'season_poster_url', 'TEXT');
          await _addColumn(db, 'media_items', 'genres_json', 'TEXT');
          await _addColumn(db, 'media_items', 'cast_json', 'TEXT');
          await _addColumn(db, 'media_items', 'country', 'TEXT');
          await _addColumn(db, 'media_items', 'runtime_minutes', 'INTEGER');
          await _addColumn(db, 'media_items', 'total_episodes', 'INTEGER');
          await _addColumn(db, 'media_items', 'air_status', 'TEXT');
          await _addColumn(db, 'media_items', 'match_confidence', 'REAL');
          await _addColumn(
              db, 'media_items', 'match_locked', 'INTEGER NOT NULL DEFAULT 0');
          await _addColumn(
              db, 'media_items', 'scraped', 'INTEGER NOT NULL DEFAULT 0');
          await db.execute('''
            CREATE TABLE IF NOT EXISTS scrape_cache (
              cache_key TEXT PRIMARY KEY,
              payload TEXT NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_cache_updated ON scrape_cache(updated_at DESC);');
          // Existing rows were scraped with the old pipeline: mark them so the
          // next scan upgrades them to the richer metadata set.
          await db.execute(
              'UPDATE media_items SET scraped = 0 WHERE tmdb_id IS NOT NULL');
        }
        if (oldVersion < 3) {
          await _addColumn(db, 'media_items', 'metadata_source', 'TEXT');
          await _addColumn(db, 'media_items', 'metadata_source_id', 'TEXT');
          // Rows scraped before v3 only know TMDB; backfill so the provider
          // badge and manual re-match screen show the right source.
          await db.execute(
              "UPDATE media_items SET metadata_source = 'tmdb', "
              "metadata_source_id = CAST(tmdb_id AS TEXT) "
              'WHERE tmdb_id IS NOT NULL AND metadata_source IS NULL');
        }
      },
    );
    return _db!;
  }

  Future<void> _addColumn(
    Database db,
    String table,
    String column,
    String definition,
  ) async {
    try {
      await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
    } catch (_) {
      // Column already exists — safe to ignore on re-run.
    }
  }

  // --- Secure Secrets ---

  Future<void> saveSourcePassword(String sourceId, String password) async {
    await _secureStorage.write(
      key: 'webdav_pwd_$sourceId',
      value: password,
    );
  }

  Future<String> getSourcePassword(String sourceId) async {
    return (await _secureStorage.read(key: 'webdav_pwd_$sourceId')) ?? '';
  }

  Future<void> deleteSourcePassword(String sourceId) async {
    await _secureStorage.delete(key: 'webdav_pwd_$sourceId');
  }

  Future<void> saveTmdbApiKey(String apiKey) async {
    await _secureStorage.write(
      key: AppConstants.secureTmdbKey,
      value: apiKey.trim(),
    );
  }

  Future<String> getTmdbApiKey() async {
    return (await _secureStorage.read(key: AppConstants.secureTmdbKey)) ?? '';
  }

  /// Optional mirror for `api.themoviedb.org`; empty means use the official host.
  Future<void> saveTmdbBaseUrl(String baseUrl) async {
    final trimmed = baseUrl.trim();
    if (trimmed.isEmpty) {
      await _secureStorage.delete(key: AppConstants.secureTmdbBaseUrl);
    } else {
      await _secureStorage.write(
        key: AppConstants.secureTmdbBaseUrl,
        value: trimmed,
      );
    }
  }

  Future<String> getTmdbBaseUrl() async {
    return (await _secureStorage.read(key: AppConstants.secureTmdbBaseUrl)) ??
        '';
  }

  /// Persisted scraping strategy: auto / tmdbOnly / bangumiOnly.
  Future<void> saveScrapeSourceMode(String modeId) async {
    await _secureStorage.write(
      key: AppConstants.secureScrapeSource,
      value: modeId,
    );
  }

  Future<String> getScrapeSourceModeId() async {
    return (await _secureStorage.read(key: AppConstants.secureScrapeSource)) ??
        'auto';
  }

  /// Typed accessor for the scraping strategy.
  Future<ScrapeSourceMode> getScrapeSourceMode() async {
    return ScrapeSourceModeLabel.fromId(await getScrapeSourceModeId());
  }

  Future<void> saveScrapeSourceModeValue(ScrapeSourceMode mode) async {
    await saveScrapeSourceMode(mode.id);
  }

  // --- WebDAV Sources ---

  Future<void> upsertWebDavSource(WebDavSource source, String password) async {
    final db = await database;
    await db.insert(
      'webdav_sources',
      source.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await saveSourcePassword(source.id, password);
  }

  Future<List<WebDavSource>> getWebDavSources() async {
    final db = await database;
    final rows = await db.query(
      'webdav_sources',
      orderBy: 'created_at DESC',
    );
    return rows.map(WebDavSource.fromDbMap).toList();
  }

  Future<WebDavSource?> getWebDavSourceById(String id) async {
    final db = await database;
    final rows = await db.query(
      'webdav_sources',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return WebDavSource.fromDbMap(rows.first);
  }

  Future<void> deleteWebDavSource(String id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'watch_progress',
        where: 'media_id IN (SELECT id FROM media_items WHERE source_id = ?)',
        whereArgs: [id],
      );
      await txn.delete(
        'media_items',
        where: 'source_id = ?',
        whereArgs: [id],
      );
      await txn.delete(
        'webdav_sources',
        where: 'id = ?',
        whereArgs: [id],
      );
    });
    await deleteSourcePassword(id);
  }

  // --- Media Items ---

  /// Inserts or updates items. Rows the user matched by hand (`match_locked`)
  /// only get their file-level columns refreshed so a rescan can never undo a
  /// manual correction.
  Future<void> upsertMediaItems(List<MediaItem> items) async {
    if (items.isEmpty) return;
    final db = await database;
    final lockedIds = await _lockedIds(items.map((e) => e.id).toList());

    final batch = db.batch();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final item in items) {
      if (lockedIds.contains(item.id)) {
        batch.update(
          'media_items',
          {
            'file_name': item.fileName,
            'extension': item.extension,
            'file_size': item.fileSize,
            'subtitles_json': _encodeSubtitles(item.subtitles),
            'updated_at': item.updatedAt?.millisecondsSinceEpoch ?? now,
          },
          where: 'id = ?',
          whereArgs: [item.id],
        );
        continue;
      }
      batch.insert(
        'media_items',
        _toDbMap(item, now),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Map<String, Object?> _toDbMap(MediaItem item, int now) {
    return {
      'id': item.id,
      'source_id': item.sourceId,
      'remote_path': item.remotePath,
      'file_name': item.fileName,
      'extension': item.extension,
      'file_size': item.fileSize,
      'media_type': item.mediaType.name,
      'title': item.title,
      'series_name': item.seriesName,
      'original_title': item.originalTitle,
      'year': item.year,
      'season_number': item.seasonNumber,
      'episode_number': item.episodeNumber,
      'episode_end_number': item.episodeEndNumber,
      'tmdb_id': item.tmdbId,
      'tmdb_kind': item.tmdbKind,
      'metadata_source': item.metadataSource,
      'metadata_source_id': item.metadataSourceId,
      'overview': item.overview,
      'tagline': item.tagline,
      'poster_url': item.posterUrl,
      'backdrop_url': item.backdropUrl,
      'episode_still_url': item.episodeStillUrl,
      'season_poster_url': item.seasonPosterUrl,
      'rating': item.rating,
      'genres_json': jsonEncode(item.genres),
      'cast_json': jsonEncode(item.castNames),
      'country': item.country,
      'runtime_minutes': item.runtimeMinutes,
      'total_episodes': item.totalEpisodes,
      'air_status': item.airStatus,
      'match_confidence': item.matchConfidence,
      'match_locked': item.matchLocked ? 1 : 0,
      'scraped': item.scraped ? 1 : 0,
      'subtitles_json': _encodeSubtitles(item.subtitles),
      'updated_at': item.updatedAt?.millisecondsSinceEpoch ?? now,
    };
  }

  String _encodeSubtitles(List<SubtitleTrackInfo> subtitles) {
    return jsonEncode(subtitles.map((e) => e.toJson()).toList());
  }

  Future<Set<String>> _lockedIds(List<String> ids) async {
    if (ids.isEmpty) return <String>{};
    final db = await database;
    final result = <String>{};
    const chunkSize = 400;
    for (var start = 0; start < ids.length; start += chunkSize) {
      final chunk = ids.sublist(
        start,
        (start + chunkSize > ids.length) ? ids.length : start + chunkSize,
      );
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await db.query(
        'media_items',
        columns: ['id'],
        where: 'match_locked = 1 AND id IN ($placeholders)',
        whereArgs: chunk,
      );
      for (final row in rows) {
        final id = row['id'] as String?;
        if (id != null) result.add(id);
      }
    }
    return result;
  }

  /// Writes TMDB metadata for one item and locks it against future rescans.
  Future<void> saveMatchedMetadata(MediaItem item, {bool lock = true}) async {
    final db = await database;
    final merged = item.copyWith(matchLocked: lock, scraped: true);
    final map = _toDbMap(merged, DateTime.now().millisecondsSinceEpoch)
      ..remove('id')
      ..remove('source_id')
      ..remove('remote_path');
    await db.update(
      'media_items',
      map,
      where: 'id = ?',
      whereArgs: [item.id],
    );
  }

  Future<List<MediaItem>> getMediaItemsForSource(String sourceId) async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT m.*, p.position_ms, p.duration_ms, p.last_watched_at
      FROM media_items m
      LEFT JOIN watch_progress p ON m.id = p.media_id
      WHERE m.source_id = ?
    ''', [sourceId]);
    return rows.map(_mapRowToMediaItem).toList();
  }

  /// Removes rows whose file disappeared from the source. Returns the count.
  Future<int> deleteMediaItemsNotIn(
      String sourceId, Set<String> keepIds) async {
    final db = await database;
    final rows = await db.query(
      'media_items',
      columns: ['id'],
      where: 'source_id = ?',
      whereArgs: [sourceId],
    );
    final stale = <String>[];
    for (final row in rows) {
      final id = row['id'] as String?;
      if (id != null && !keepIds.contains(id)) stale.add(id);
    }
    if (stale.isEmpty) return 0;
    const chunkSize = 400;
    for (var start = 0; start < stale.length; start += chunkSize) {
      final chunk = stale.sublist(
        start,
        (start + chunkSize > stale.length) ? stale.length : start + chunkSize,
      );
      final placeholders = List.filled(chunk.length, '?').join(',');
      await db.delete(
        'watch_progress',
        where: 'media_id IN ($placeholders)',
        whereArgs: chunk,
      );
      await db.delete(
        'media_items',
        where: 'id IN ($placeholders)',
        whereArgs: chunk,
      );
    }
    return stale.length;
  }

  Future<List<MediaItem>> getAllMediaItems() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT m.*, p.position_ms, p.duration_ms, p.last_watched_at
      FROM media_items m
      LEFT JOIN watch_progress p ON m.id = p.media_id
      ORDER BY COALESCE(p.last_watched_at, m.updated_at) DESC
    ''');
    return rows.map(_mapRowToMediaItem).toList();
  }

  Future<MediaItem?> getMediaItemById(String id) async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT m.*, p.position_ms, p.duration_ms, p.last_watched_at
      FROM media_items m
      LEFT JOIN watch_progress p ON m.id = p.media_id
      WHERE m.id = ?
      LIMIT 1
    ''', [id]);
    if (rows.isEmpty) return null;
    return _mapRowToMediaItem(rows.first);
  }

  Future<void> updateWatchProgress({
    required String mediaId,
    required int positionMs,
    required int durationMs,
  }) async {
    final db = await database;
    await db.insert(
      'watch_progress',
      {
        'media_id': mediaId,
        'position_ms': positionMs,
        'duration_ms': durationMs,
        'last_watched_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // --- Scrape Cache ---

  Future<Map<String, dynamic>?> getScrapeCache(String key) async {
    final db = await database;
    final rows = await db.query(
      'scrape_cache',
      where: 'cache_key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final payload = rows.first['payload'] as String?;
    if (payload == null || payload.isEmpty) return null;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map<String, dynamic>) return decoded;
      return <String, dynamic>{'__value': decoded};
    } catch (_) {
      return null;
    }
  }

  Future<void> putScrapeCache(String key, Object? payload) async {
    final db = await database;
    await db.insert(
      'scrape_cache',
      {
        'cache_key': key,
        'payload': jsonEncode(payload),
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> pruneScrapeCache({int keepDays = 30}) async {
    final db = await database;
    final cutoff = DateTime.now()
        .subtract(Duration(days: keepDays))
        .millisecondsSinceEpoch;
    await db.delete(
      'scrape_cache',
      where: 'updated_at < ?',
      whereArgs: [cutoff],
    );
  }

  Future<void> clearScrapeCache() async {
    final db = await database;
    await db.delete('scrape_cache');
  }

  MediaItem _mapRowToMediaItem(Map<String, dynamic> row) {
    final subtitles = _decodeSubtitles(row['subtitles_json'] as String?);
    final genres = _decodeStringList(row['genres_json'] as String?);
    final cast = _decodeStringList(row['cast_json'] as String?);

    final typeStr = row['media_type'] as String? ?? 'unknown';
    final mediaType = MediaType.values.firstWhere(
      (e) => e.name == typeStr,
      orElse: () => MediaType.unknown,
    );

    return MediaItem(
      id: row['id'] as String,
      sourceId: row['source_id'] as String,
      remotePath: row['remote_path'] as String,
      fileName: row['file_name'] as String,
      extension: row['extension'] as String,
      fileSize: row['file_size'] as int? ?? 0,
      mediaType: mediaType,
      title: row['title'] as String?,
      seriesName: row['series_name'] as String?,
      originalTitle: row['original_title'] as String?,
      year: row['year'] as int?,
      seasonNumber: row['season_number'] as int?,
      episodeNumber: row['episode_number'] as int?,
      episodeEndNumber: row['episode_end_number'] as int?,
      tmdbId: row['tmdb_id'] as int?,
      tmdbKind: row['tmdb_kind'] as String?,
      metadataSource: row['metadata_source'] as String?,
      metadataSourceId: row['metadata_source_id'] as String?,
      overview: row['overview'] as String?,
      tagline: row['tagline'] as String?,
      posterUrl: row['poster_url'] as String?,
      backdropUrl: row['backdrop_url'] as String?,
      episodeStillUrl: row['episode_still_url'] as String?,
      seasonPosterUrl: row['season_poster_url'] as String?,
      rating: (row['rating'] as num?)?.toDouble(),
      genres: genres,
      castNames: cast,
      country: row['country'] as String?,
      runtimeMinutes: row['runtime_minutes'] as int?,
      totalEpisodes: row['total_episodes'] as int?,
      airStatus: row['air_status'] as String?,
      matchConfidence: (row['match_confidence'] as num?)?.toDouble(),
      matchLocked: (row['match_locked'] as int? ?? 0) == 1,
      scraped: (row['scraped'] as int? ?? 0) == 1,
      subtitles: subtitles,
      positionMs: row['position_ms'] as int? ?? 0,
      durationMs: row['duration_ms'] as int? ?? 0,
      lastWatchedAt: row['last_watched_at'] != null
          ? DateTime.fromMillisecondsSinceEpoch(row['last_watched_at'] as int)
          : null,
      updatedAt: row['updated_at'] != null
          ? DateTime.fromMillisecondsSinceEpoch(row['updated_at'] as int)
          : null,
    );
  }

  List<SubtitleTrackInfo> _decodeSubtitles(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map((e) => SubtitleTrackInfo.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  List<String> _decodeStringList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded.map((e) => e.toString()).toList();
    } catch (_) {
      return const [];
    }
  }
}
