import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../core/constants.dart';
import '../../models/media_item.dart';
import '../../models/webdav_source.dart';

final databaseServiceProvider = Provider<DatabaseService>((ref) {
  return DatabaseService();
});

class DatabaseService {
  Database? _db;
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();

  Future<Database> get database async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    final fullPath = p.join(dbPath, 'lumina_cast.db');
    _db = await openDatabase(
      fullPath,
      version: 1,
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
            year INTEGER,
            season_number INTEGER,
            episode_number INTEGER,
            tmdb_id INTEGER,
            overview TEXT,
            poster_url TEXT,
            backdrop_url TEXT,
            rating REAL,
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

        await db.execute(
            'CREATE INDEX idx_media_source ON media_items(source_id);');
        await db.execute(
            'CREATE INDEX idx_media_type ON media_items(media_type);');
        await db.execute(
            'CREATE INDEX idx_progress_watched ON watch_progress(last_watched_at DESC);');
      },
    );
    return _db!;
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

  Future<void> upsertMediaItems(List<MediaItem> items) async {
    if (items.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final item in items) {
      batch.insert(
        'media_items',
        {
          'id': item.id,
          'source_id': item.sourceId,
          'remote_path': item.remotePath,
          'file_name': item.fileName,
          'extension': item.extension,
          'file_size': item.fileSize,
          'media_type': item.mediaType.name,
          'title': item.title,
          'series_name': item.seriesName,
          'year': item.year,
          'season_number': item.seasonNumber,
          'episode_number': item.episodeNumber,
          'tmdb_id': item.tmdbId,
          'overview': item.overview,
          'poster_url': item.posterUrl,
          'backdrop_url': item.backdropUrl,
          'rating': item.rating,
          'subtitles_json': jsonEncode(
            item.subtitles.map((e) => e.toJson()).toList(),
          ),
          'updated_at': (item.updatedAt?.millisecondsSinceEpoch) ?? now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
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

  MediaItem _mapRowToMediaItem(Map<String, dynamic> row) {
    final subtitlesRaw = row['subtitles_json'] as String?;
    final subtitles = <SubtitleTrackInfo>[];
    if (subtitlesRaw != null && subtitlesRaw.isNotEmpty) {
      final decoded = jsonDecode(subtitlesRaw) as List<dynamic>;
      for (final e in decoded) {
        subtitles.add(SubtitleTrackInfo.fromJson(e as Map<String, dynamic>));
      }
    }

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
      year: row['year'] as int?,
      seasonNumber: row['season_number'] as int?,
      episodeNumber: row['episode_number'] as int?,
      tmdbId: row['tmdb_id'] as int?,
      overview: row['overview'] as String?,
      posterUrl: row['poster_url'] as String?,
      backdropUrl: row['backdrop_url'] as String?,
      rating: (row['rating'] as num?)?.toDouble(),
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
}
