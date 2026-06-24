import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Singleton SQLite helper for `vistream.db`.
///
/// This desktop application runs on Windows / macOS / Linux, so it uses
/// `sqflite_common_ffi` (the FFI implementation backed by the bundled SQLite3
/// library) rather than the mobile-only `sqflite` plugin. [init] must be called
/// once from `main()` before any repository is used.
///
/// The service owns schema creation, indexes, foreign-key enforcement and
/// versioned migrations. All CRUD lives in the repository layer
/// (`lib/repositories/`).
class DatabaseService {
  DatabaseService._();

  /// Global instance used across the app.
  static final DatabaseService instance = DatabaseService._();

  /// File name of the database, as specified by the project requirements.
  static const String databaseName = 'vistream.db';

  /// Current schema version. Bump this and add a branch in [_onUpgrade] when
  /// the schema changes.
  ///
  /// v2 replaced the generic movie-rental schema (users/movies/reviews/
  /// scene_bookmarks/watch_history) with the video-centric schema below, which
  /// persists Favorites, Recently Played, Watch Later and Continue Watching for
  /// both LOCAL files and NETWORK (URL) videos.
  ///
  /// v3 adds YouTube playlist support: playlists, playlist_videos, and
  /// playlist_progress tables for multi-video playlist playback and resume.
  ///
  /// v4 adds a source_type column to playlists so the same tables hold both
  /// YouTube imports and user-created local playlists.
  ///
  /// v5 adds url_cache and metadata_cache tables for persistent YouTube URL/
  /// metadata caching with 7-day TTL, reducing yt-dlp calls on replay.
  ///
  /// v6 adds a completed_at column to playback_history so History can show a
  /// "Completed" state for fully-watched videos (whose continue_watching resume
  /// row is cleared at >= 95%, otherwise leaving them indistinguishable from 0%).
  ///
  /// v7 adds a playback_prefs table that remembers, per video, the chosen
  /// subtitle file, subtitle offset, subtitle display settings, and audio track,
  /// so they are restored on resume across sessions (Tasks 16 & 14).
  static const int databaseVersion = 7;

  Database? _db;

  /// The open database handle. Throws if [init] has not completed.
  Database get db {
    final database = _db;
    if (database == null) {
      throw StateError(
        'DatabaseService.init() must be awaited before accessing the database.',
      );
    }
    return database;
  }

  bool get isInitialized => _db != null;

  // ---------------------------------------------------------------------------
  // Initialization
  // ---------------------------------------------------------------------------

  /// Initializes the FFI SQLite backend and opens (creating/migrating as
  /// needed) the database. Safe to call multiple times — subsequent calls are
  /// no-ops once the database is open.
  ///
  /// [pathOverride] lets tests open an in-memory database
  /// (`inMemoryDatabasePath`) without depending on `path_provider`. Production
  /// callers omit it and the file lands in the app-support directory.
  Future<Database> init({String? pathOverride}) async {
    if (_db != null) return _db!;

    // Register the FFI factory for desktop platforms.
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final dbPath = pathOverride ?? await _resolveDatabasePath();

    _db = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: databaseVersion,
        onConfigure: _onConfigure,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
      ),
    );

    return _db!;
  }

  /// Computes the absolute on-disk path for the database file.
  ///
  /// When running from the project root (i.e. `flutter run`), the DB is placed
  /// in `<project>/database/vistream.db` so it is visible inside the project
  /// folder. For a standalone release exe the fallback is the standard
  /// application-support directory.
  Future<String> _resolveDatabasePath() async {
    // Use project-local `database/` folder when running from the project root.
    final projectDb = Directory(p.join(Directory.current.path, 'database'));
    Directory dbDir;
    if (File(p.join(Directory.current.path, 'pubspec.yaml')).existsSync()) {
      dbDir = projectDb;
    } else {
      dbDir = await getApplicationSupportDirectory();
    }
    if (!dbDir.existsSync()) dbDir.createSync(recursive: true);

    final newPath = p.join(dbDir.path, databaseName);

    // Migrate legacy name from AppData if present (one-time rename).
    final supportDir = await getApplicationSupportDirectory();
    final oldPath = p.join(supportDir.path, 'private_cloud_theater.db');
    if (!File(newPath).existsSync() && File(oldPath).existsSync()) {
      await File(oldPath).rename(newPath);
    }

    return newPath;
  }

  Future<void> _onConfigure(Database db) async {
    // Enforce foreign-key constraints (off by default in SQLite).
    await db.execute('PRAGMA foreign_keys = ON');
  }

  // ---------------------------------------------------------------------------
  // Schema creation (version 2)
  // ---------------------------------------------------------------------------

  Future<void> _onCreate(Database db, int version) async {
    final batch = db.batch();

    // Catalog of every video the app has touched, LOCAL or NETWORK.
    //
    // [source_key] is the natural key used for upserts. It is the file path for
    // local files and the source URL for network videos, so a single index
    // works for both and there are never duplicate rows for the same video.
    batch.execute('''
      CREATE TABLE videos (
        id               INTEGER PRIMARY KEY AUTOINCREMENT,
        source_key       TEXT NOT NULL UNIQUE,
        video_type       TEXT NOT NULL,
        source_platform  TEXT,
        title            TEXT NOT NULL,
        file_path        TEXT,
        source_url       TEXT,
        thumbnail_path   TEXT,
        duration_seconds INTEGER,
        resolution       TEXT,
        file_size        INTEGER,
        format           TEXT,
        created_at       TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    // Recently Played. One row per video; replaying bumps played_at and the
    // play_count. Drives both the "all" and the "Network" history views.
    batch.execute('''
      CREATE TABLE playback_history (
        video_id     INTEGER PRIMARY KEY
                     REFERENCES videos(id) ON DELETE CASCADE,
        played_at    TEXT DEFAULT CURRENT_TIMESTAMP,
        play_count   INTEGER DEFAULT 1,
        completed_at TEXT
      )
    ''');

    batch.execute('''
      CREATE TABLE favorites (
        video_id INTEGER PRIMARY KEY
                 REFERENCES videos(id) ON DELETE CASCADE,
        added_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    batch.execute('''
      CREATE TABLE watch_later (
        video_id INTEGER PRIMARY KEY
                 REFERENCES videos(id) ON DELETE CASCADE,
        added_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    // Resume-from-last-position. progress is a percentage (0..100).
    batch.execute('''
      CREATE TABLE continue_watching (
        video_id         INTEGER PRIMARY KEY
                         REFERENCES videos(id) ON DELETE CASCADE,
        position_seconds INTEGER NOT NULL,
        duration_seconds INTEGER NOT NULL,
        progress         REAL NOT NULL,
        last_watched     TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    batch.execute('''
      CREATE TABLE settings (
        key   TEXT PRIMARY KEY,
        value TEXT
      )
    ''');

    // Playlist support (v3; source_type added in v4).
    batch.execute('''
      CREATE TABLE playlists (
        id                    INTEGER PRIMARY KEY AUTOINCREMENT,
        youtube_playlist_id   TEXT NOT NULL UNIQUE,
        title                 TEXT NOT NULL,
        thumbnail             TEXT,
        total_videos          INTEGER,
        source_type           TEXT NOT NULL DEFAULT 'YOUTUBE',
        created_at            TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at            TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    batch.execute('''
      CREATE TABLE playlist_videos (
        id               INTEGER PRIMARY KEY AUTOINCREMENT,
        playlist_id      INTEGER NOT NULL
                         REFERENCES playlists(id) ON DELETE CASCADE,
        youtube_video_id TEXT NOT NULL,
        title            TEXT NOT NULL,
        thumbnail        TEXT,
        position         INTEGER NOT NULL,
        UNIQUE(playlist_id, position)
      )
    ''');

    batch.execute('''
      CREATE TABLE playlist_progress (
        id                INTEGER PRIMARY KEY AUTOINCREMENT,
        playlist_id       INTEGER NOT NULL UNIQUE
                          REFERENCES playlists(id) ON DELETE CASCADE,
        current_video_id  INTEGER
                          REFERENCES playlist_videos(id) ON DELETE SET NULL,
        playback_position INTEGER NOT NULL DEFAULT 0,
        last_opened       TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    // Cache for resolved YouTube URLs (v5). Reduces yt-dlp calls on replay.
    // 7-day TTL; old entries are auto-deleted when cache exceeds 500 items.
    batch.execute('''
      CREATE TABLE url_cache (
        id        INTEGER PRIMARY KEY AUTOINCREMENT,
        url       TEXT NOT NULL UNIQUE,
        video_url TEXT NOT NULL,
        audio_url TEXT,
        cached_at TEXT DEFAULT CURRENT_TIMESTAMP,
        expires_at TEXT
      )
    ''');

    batch.execute('''
      CREATE TABLE metadata_cache (
        id               INTEGER PRIMARY KEY AUTOINCREMENT,
        url              TEXT NOT NULL UNIQUE,
        title            TEXT,
        thumbnail_url    TEXT,
        duration_seconds INTEGER,
        cached_at        TEXT DEFAULT CURRENT_TIMESTAMP,
        expires_at       TEXT
      )
    ''');

    // Per-video subtitle/audio preferences (v7). Restored on resume so the user
    // doesn't re-pick their subtitle file/track and audio track each session.
    batch.execute('''
      CREATE TABLE playback_prefs (
        video_id          INTEGER PRIMARY KEY
                          REFERENCES videos(id) ON DELETE CASCADE,
        subtitle_file     TEXT,
        subtitle_offset_ms INTEGER NOT NULL DEFAULT 0,
        subtitle_settings TEXT,
        audio_track_id    TEXT,
        updated_at        TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    batch.execute('CREATE INDEX ix_videos_type ON videos(video_type)');
    batch.execute(
      'CREATE INDEX ix_history_played_at ON playback_history(played_at DESC)',
    );
    batch.execute(
      'CREATE INDEX ix_continue_last ON continue_watching(last_watched DESC)',
    );
    batch.execute('CREATE INDEX ix_playlist_videos_id ON playlist_videos(playlist_id)');
    batch.execute('CREATE INDEX ix_url_cache_expires ON url_cache(expires_at)');
    batch.execute('CREATE INDEX ix_metadata_cache_expires ON metadata_cache(expires_at)');

    await batch.commit(noResult: true);
  }

  // ---------------------------------------------------------------------------
  // Migrations
  // ---------------------------------------------------------------------------

  /// Applies incremental migrations between [oldVersion] and [newVersion].
  ///
  /// Each future schema change adds its own `if (oldVersion < N)` block so that
  /// databases created at any prior version upgrade cleanly.
  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      // v1 stored only throwaway test data in a generic movie-rental schema.
      // Drop those tables and (re)create the v2 video-centric schema.
      final batch = db.batch();
      for (final table in const [
        'watch_history',
        'scene_bookmarks',
        'reviews',
        'favorites',
        'movies',
        'users',
      ]) {
        batch.execute('DROP TABLE IF EXISTS $table');
      }
      await batch.commit(noResult: true);
      // _onCreate builds the *latest* schema (all tables/indexes through the
      // current version), so the database is already fully migrated. Returning
      // here avoids the incremental blocks below re-running `CREATE TABLE` for
      // tables that now exist (e.g. `playlists`), which would throw "table
      // already exists" and abort opening the database.
      await _onCreate(db, newVersion);
      return;
    }
    if (oldVersion < 3) {
      // v3 adds YouTube playlist support.
      final batch = db.batch();
      batch.execute('''
        CREATE TABLE playlists (
          id                    INTEGER PRIMARY KEY AUTOINCREMENT,
          youtube_playlist_id   TEXT NOT NULL UNIQUE,
          title                 TEXT NOT NULL,
          thumbnail             TEXT,
          total_videos          INTEGER,
          created_at            TEXT DEFAULT CURRENT_TIMESTAMP,
          updated_at            TEXT DEFAULT CURRENT_TIMESTAMP
        )
      ''');
      batch.execute('''
        CREATE TABLE playlist_videos (
          id               INTEGER PRIMARY KEY AUTOINCREMENT,
          playlist_id      INTEGER NOT NULL
                           REFERENCES playlists(id) ON DELETE CASCADE,
          youtube_video_id TEXT NOT NULL,
          title            TEXT NOT NULL,
          thumbnail        TEXT,
          position         INTEGER NOT NULL,
          UNIQUE(playlist_id, position)
        )
      ''');
      batch.execute('''
        CREATE TABLE playlist_progress (
          id                INTEGER PRIMARY KEY AUTOINCREMENT,
          playlist_id       INTEGER NOT NULL UNIQUE
                            REFERENCES playlists(id) ON DELETE CASCADE,
          current_video_id  INTEGER
                            REFERENCES playlist_videos(id) ON DELETE SET NULL,
          playback_position INTEGER NOT NULL DEFAULT 0,
          last_opened       TEXT DEFAULT CURRENT_TIMESTAMP
        )
      ''');
      batch.execute('CREATE INDEX ix_playlist_videos_id ON playlist_videos(playlist_id)');
      await batch.commit(noResult: true);
    }
    if (oldVersion < 4) {
      // v4 adds source_type to playlists (LOCAL vs YOUTUBE). Existing rows are
      // all YouTube imports, so the DEFAULT backfills them correctly.
      await db.execute(
        "ALTER TABLE playlists ADD COLUMN source_type TEXT NOT NULL DEFAULT 'YOUTUBE'",
      );
    }

    if (oldVersion < 5) {
      // v5 adds URL and metadata caching for faster replay (no yt-dlp re-resolve).
      await db.execute('''
        CREATE TABLE url_cache (
          id        INTEGER PRIMARY KEY AUTOINCREMENT,
          url       TEXT NOT NULL UNIQUE,
          video_url TEXT NOT NULL,
          audio_url TEXT,
          cached_at TEXT DEFAULT CURRENT_TIMESTAMP,
          expires_at TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE metadata_cache (
          id               INTEGER PRIMARY KEY AUTOINCREMENT,
          url              TEXT NOT NULL UNIQUE,
          title            TEXT,
          thumbnail_url    TEXT,
          duration_seconds INTEGER,
          cached_at        TEXT DEFAULT CURRENT_TIMESTAMP,
          expires_at       TEXT
        )
      ''');
      await db.execute('CREATE INDEX ix_url_cache_expires ON url_cache(expires_at)');
      await db.execute('CREATE INDEX ix_metadata_cache_expires ON metadata_cache(expires_at)');
    }

    if (oldVersion < 6) {
      // v6 adds completed_at to playback_history for the History "Completed"
      // state. Existing rows backfill to NULL (not completed).
      await db.execute('ALTER TABLE playback_history ADD COLUMN completed_at TEXT');
    }

    if (oldVersion < 7) {
      // v7 adds per-video subtitle/audio preferences (Tasks 16 & 14).
      await db.execute('''
        CREATE TABLE playback_prefs (
          video_id          INTEGER PRIMARY KEY
                            REFERENCES videos(id) ON DELETE CASCADE,
          subtitle_file     TEXT,
          subtitle_offset_ms INTEGER NOT NULL DEFAULT 0,
          subtitle_settings TEXT,
          audio_track_id    TEXT,
          updated_at        TEXT DEFAULT CURRENT_TIMESTAMP
        )
      ''');
    }
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /// Closes the database. Mainly used in tests; the app keeps it open for its
  /// whole lifetime.
  Future<void> close() async {
    await _db?.close();
    _db = null;
  }

  /// Deletes the database file from disk (e.g. for a hard reset). The database
  /// is closed first if open.
  Future<void> deleteDatabaseFile() async {
    await close();
    final path = await _resolveDatabasePath();
    final file = File(path);
    if (file.existsSync()) {
      await file.delete();
    }
  }
}
