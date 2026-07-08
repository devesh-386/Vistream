import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/db_models.dart';
import '../services/database_service.dart';

/// Base class giving every repository access to the shared [Database] handle.
abstract class _BaseRepository {
  _BaseRepository([DatabaseService? service])
      : _service = service ?? DatabaseService.instance;

  final DatabaseService _service;

  Database get _db => _service.db;
}

// ---------------------------------------------------------------------------
// Videos catalog
// ---------------------------------------------------------------------------

class VideoRepository extends _BaseRepository {
  VideoRepository([super.service]);

  /// Inserts the video if no row exists for its [VideoRow.sourceKey], otherwise
  /// refreshes the catalog metadata and returns the existing row id. Works for
  /// both LOCAL files and NETWORK URLs because the key is `source_key`.
  Future<int> upsertBySourceKey(VideoRow video) async {
    final existing = await findBySourceKey(video.sourceKey);
    if (existing != null) {
      // Keep metadata fresh (e.g. a thumbnail or duration resolved later) but
      // never duplicate the catalog row.
      await _db.update(
        'videos',
        video.copyWith(id: existing.id).toMap(),
        where: 'id = ?',
        whereArgs: [existing.id],
      );
      return existing.id!;
    }
    return _db.insert('videos', video.toMap());
  }

  Future<VideoRow?> findById(int id) async {
    final rows =
        await _db.query('videos', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : VideoRow.fromMap(rows.first);
  }

  Future<VideoRow?> findBySourceKey(String sourceKey) async {
    final rows = await _db.query(
      'videos',
      where: 'source_key = ?',
      whereArgs: [sourceKey],
      limit: 1,
    );
    return rows.isEmpty ? null : VideoRow.fromMap(rows.first);
  }
}

// ---------------------------------------------------------------------------
// Favorites
// ---------------------------------------------------------------------------

class FavoriteRepository extends _BaseRepository {
  FavoriteRepository([super.service]);

  Future<void> add(int videoId) {
    return _db.insert(
      'favorites',
      {'video_id': videoId},
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<int> remove(int videoId) {
    return _db.delete('favorites', where: 'video_id = ?', whereArgs: [videoId]);
  }

  Future<bool> isFavorite(int videoId) async {
    final rows = await _db.query(
      'favorites',
      where: 'video_id = ?',
      whereArgs: [videoId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Favorited videos, most-recently added first.
  Future<List<VideoRow>> videos() async {
    final rows = await _db.rawQuery('''
      SELECT v.* FROM videos v
      INNER JOIN favorites f ON f.video_id = v.id
      ORDER BY f.added_at DESC, f.video_id DESC
    ''');
    return rows.map(VideoRow.fromMap).toList();
  }
}

// ---------------------------------------------------------------------------
// Watch Later
// ---------------------------------------------------------------------------

class WatchLaterRepository extends _BaseRepository {
  WatchLaterRepository([super.service]);

  Future<void> add(int videoId) {
    return _db.insert(
      'watch_later',
      {'video_id': videoId},
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<int> remove(int videoId) {
    return _db
        .delete('watch_later', where: 'video_id = ?', whereArgs: [videoId]);
  }

  Future<List<VideoRow>> videos() async {
    final rows = await _db.rawQuery('''
      SELECT v.* FROM videos v
      INNER JOIN watch_later w ON w.video_id = v.id
      ORDER BY w.added_at DESC, w.video_id DESC
    ''');
    return rows.map(VideoRow.fromMap).toList();
  }

  /// When each video was saved to Watch Later, keyed by video id — drives the
  /// "Added X ago" label on the Watch Later screen.
  Future<Map<int, DateTime>> addedAtByVideoId() async {
    final rows = await _db.query('watch_later');
    final result = <int, DateTime>{};
    for (final row in rows) {
      final added = row['added_at'];
      if (added is String) {
        // SQLite CURRENT_TIMESTAMP is UTC but carries no zone suffix — mark it
        // as UTC so the relative label is correct in the local timezone.
        final iso = added.contains('Z') || added.contains('+')
            ? added
            : '${added.replaceFirst(' ', 'T')}Z';
        final parsed = DateTime.tryParse(iso);
        if (parsed != null) result[row['video_id'] as int] = parsed.toLocal();
      }
    }
    return result;
  }
}

// ---------------------------------------------------------------------------
// Playback history (Recently Played)
// ---------------------------------------------------------------------------

class HistoryRepository extends _BaseRepository {
  HistoryRepository([super.service]);

  /// Records (or refreshes) a playback entry. There is at most one row per
  /// video; replaying bumps `played_at` to now, increments `play_count`, and
  /// clears any prior `completed_at` (starting a video means it's no longer in a
  /// "Completed" state until it finishes again).
  Future<void> record(int videoId) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final updated = await _db.update(
      'playback_history',
      {'played_at': nowIso, 'completed_at': null},
      where: 'video_id = ?',
      whereArgs: [videoId],
    );
    if (updated == 0) {
      await _db.insert('playback_history', {
        'video_id': videoId,
        'played_at': nowIso,
        'play_count': 1,
      });
    } else {
      await _db.rawUpdate(
        'UPDATE playback_history SET play_count = play_count + 1 '
        'WHERE video_id = ?',
        [videoId],
      );
    }
  }

  /// Marks a video as fully watched. Called when playback passes the completion
  /// threshold (>= 95%), so History can show "Completed" even though the resume
  /// (continue_watching) row is cleared at that point.
  Future<void> markCompleted(int videoId) async {
    await _db.update(
      'playback_history',
      {'completed_at': DateTime.now().toUtc().toIso8601String()},
      where: 'video_id = ?',
      whereArgs: [videoId],
    );
  }

  /// Set of video ids that have been watched to completion (completed_at set).
  Future<Set<int>> completedVideoIds() async {
    final rows = await _db.query(
      'playback_history',
      columns: ['video_id'],
      where: 'completed_at IS NOT NULL',
    );
    return rows.map((r) => r['video_id'] as int).toSet();
  }

  /// Played videos, most-recent first. When [videoType] is given (e.g.
  /// [VideoKind.network]) only videos of that type are returned, which powers
  /// the Local/Network history filter.
  Future<List<VideoRow>> videos({String? videoType}) async {
    final where = videoType == null ? '' : 'WHERE v.video_type = ?';
    final args = videoType == null ? const <Object?>[] : [videoType];
    final rows = await _db.rawQuery('''
      SELECT v.* FROM videos v
      INNER JOIN playback_history p ON p.video_id = v.id
      $where
      ORDER BY p.played_at DESC, p.video_id DESC
    ''', args);
    return rows.map(VideoRow.fromMap).toList();
  }

  /// Map of video id -> last played time, used to populate `lastPlayed` on
  /// reconstructed items without a second round-trip per row.
  Future<Map<int, DateTime>> playedAtByVideoId() async {
    final rows = await _db.query('playback_history');
    final result = <int, DateTime>{};
    for (final row in rows) {
      final played = row['played_at'];
      if (played is String) {
        final parsed = DateTime.tryParse(played);
        if (parsed != null) result[row['video_id'] as int] = parsed.toLocal();
      }
    }
    return result;
  }

  Future<int> clear() => _db.delete('playback_history');
}

// ---------------------------------------------------------------------------
// Continue Watching
// ---------------------------------------------------------------------------

class ContinueWatchingRepository extends _BaseRepository {
  ContinueWatchingRepository([super.service]);

  /// Upserts the resume position for a video.
  Future<void> save(ContinueWatchingRow row) {
    return _db.insert(
      'continue_watching',
      row.toMap()
        ..putIfAbsent(
          'last_watched',
          () => DateTime.now().toUtc().toIso8601String(),
        ),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<int> clear(int videoId) {
    return _db
        .delete('continue_watching', where: 'video_id = ?', whereArgs: [videoId]);
  }

  Future<ContinueWatchingRow?> forVideo(int videoId) async {
    final rows = await _db.query(
      'continue_watching',
      where: 'video_id = ?',
      whereArgs: [videoId],
      limit: 1,
    );
    return rows.isEmpty ? null : ContinueWatchingRow.fromMap(rows.first);
  }

  /// Map of video_id -> ContinueWatchingRow for all in-progress videos.
  /// Efficient lookup used when joining history with progress data.
  Future<Map<int, ContinueWatchingRow>> progressByVideoId() async {
    final rows = await _db.query(
      'continue_watching',
      where: 'progress < 95',
    );
    final result = <int, ContinueWatchingRow>{};
    for (final row in rows) {
      final r = ContinueWatchingRow.fromMap(row);
      result[r.videoId] = r;
    }
    return result;
  }

  /// In-progress videos joined to their catalog rows, most-recent first.
  /// Finished videos (>= 95%) are excluded so they don't linger on the shelf.
  Future<List<({VideoRow video, ContinueWatchingRow progress})>> entries() async {
    final rows = await _db.rawQuery('''
      SELECT v.*,
             c.position_seconds AS c_position,
             c.duration_seconds AS c_duration,
             c.progress         AS c_progress,
             c.last_watched     AS c_last_watched
      FROM videos v
      INNER JOIN continue_watching c ON c.video_id = v.id
      WHERE c.progress < 95
      ORDER BY c.last_watched DESC
    ''');
    return rows.map((row) {
      final video = VideoRow.fromMap(row);
      final progress = ContinueWatchingRow.fromMap({
        'video_id': video.id,
        'position_seconds': row['c_position'],
        'duration_seconds': row['c_duration'],
        'progress': row['c_progress'],
        'last_watched': row['c_last_watched'],
      });
      return (video: video, progress: progress);
    }).toList();
  }
}

// ---------------------------------------------------------------------------
// YouTube Playlists
// ---------------------------------------------------------------------------

class PlaylistRepository extends _BaseRepository {
  PlaylistRepository([super.service]);

  /// Inserts or updates a playlist and returns its ID.
  Future<int> upsertPlaylist(PlaylistRow playlist) async {
    final existing = await findByYoutubeId(playlist.youtubePlaylistId);
    if (existing != null) {
      await _db.update(
        'playlists',
        playlist.copyWith(id: existing.id).toMap(),
        where: 'id = ?',
        whereArgs: [existing.id],
      );
      return existing.id!;
    }
    return _db.insert('playlists', playlist.toMap());
  }

  /// Inserts all videos for a playlist (replaces existing).
  Future<void> insertPlaylistVideos(
      int playlistId, List<PlaylistVideoRow> videos) async {
    await _db.delete('playlist_videos',
        where: 'playlist_id = ?', whereArgs: [playlistId]);
    final batch = _db.batch();
    for (final video in videos) {
      batch.insert('playlist_videos', video.toMap());
    }
    await batch.commit();
  }

  /// Gets playlist with all its videos.
  Future<PlaylistWithVideos?> getPlaylistWithVideos(int playlistId) async {
    final playlist = await findById(playlistId);
    if (playlist == null) return null;
    final rows = await _db.query(
      'playlist_videos',
      where: 'playlist_id = ?',
      whereArgs: [playlistId],
      orderBy: 'position ASC',
    );
    final videos = rows.map(PlaylistVideoRow.fromMap).toList();
    return PlaylistWithVideos(playlist: playlist, videos: videos);
  }

  /// Lists all playlists, newest first. When [sourceType] is given (LOCAL /
  /// YOUTUBE), only playlists of that kind are returned.
  Future<List<PlaylistRow>> listAll({String? sourceType}) async {
    final rows = await _db.query(
      'playlists',
      where: sourceType == null ? null : 'source_type = ?',
      whereArgs: sourceType == null ? null : [sourceType],
      orderBy: 'created_at DESC',
    );
    return rows.map(PlaylistRow.fromMap).toList();
  }

  /// Creates an empty local playlist and returns its id.
  Future<int> createLocalPlaylist(String title, {required String syntheticKey}) {
    final playlist = PlaylistRow(
      youtubePlaylistId: syntheticKey,
      title: title,
      totalVideos: 0,
      sourceType: PlaylistKind.local,
    );
    return _db.insert('playlists', playlist.toMap());
  }

  /// Appends a single video to the end of a playlist and refreshes
  /// total_videos. Used by the "Add to Playlist" action on local videos.
  ///
  /// FIFO cover: the first video added becomes the playlist's cover thumbnail.
  /// Returns false (no-op) if [sourceKey] is already in the playlist.
  Future<bool> addVideoToPlaylist(
    int playlistId, {
    required String sourceKey,
    required String title,
    String? thumbnail,
  }) async {
    final dupe = await _db.query(
      'playlist_videos',
      columns: ['id'],
      where: 'playlist_id = ? AND youtube_video_id = ?',
      whereArgs: [playlistId, sourceKey],
      limit: 1,
    );
    if (dupe.isNotEmpty) return false;

    final countRow = await _db.rawQuery(
      'SELECT COUNT(*) AS c FROM playlist_videos WHERE playlist_id = ?',
      [playlistId],
    );
    final nextPos = (countRow.first['c'] as int?) ?? 0;
    await _db.insert('playlist_videos', {
      'playlist_id': playlistId,
      'youtube_video_id': sourceKey,
      'title': title,
      if (thumbnail != null) 'thumbnail': thumbnail,
      'position': nextPos,
    });
    await _db.update(
      'playlists',
      {
        'total_videos': nextPos + 1,
        // First video in → it's the cover (FIFO head).
        if (nextPos == 0 && thumbnail != null) 'thumbnail': thumbnail,
      },
      where: 'id = ?',
      whereArgs: [playlistId],
    );
    return true;
  }

  /// Adds several videos to a playlist in one batch — used by "Add Folder"
  /// (every video in a chosen folder) and multi-select in the library grid.
  /// Videos already in the playlist are silently skipped. Sets the cover from
  /// the first newly-added item only if the playlist had no videos (and thus
  /// no cover) before this call. Returns how many were actually inserted.
  Future<int> addVideosToPlaylist(
    int playlistId,
    List<({String sourceKey, String title, String? thumbnail})> videos,
  ) async {
    if (videos.isEmpty) return 0;

    final existingRows = await _db.query(
      'playlist_videos',
      columns: ['youtube_video_id'],
      where: 'playlist_id = ?',
      whereArgs: [playlistId],
    );
    final existingKeys =
        existingRows.map((r) => r['youtube_video_id'] as String).toSet();
    final toAdd = <({String sourceKey, String title, String? thumbnail})>[];
    final seen = <String>{};
    for (final v in videos) {
      if (existingKeys.contains(v.sourceKey) || !seen.add(v.sourceKey)) {
        continue;
      }
      toAdd.add(v);
    }
    if (toAdd.isEmpty) return 0;

    var nextPos = existingKeys.length;
    final wasEmpty = nextPos == 0;

    final batch = _db.batch();
    for (final v in toAdd) {
      batch.insert('playlist_videos', {
        'playlist_id': playlistId,
        'youtube_video_id': v.sourceKey,
        'title': v.title,
        if (v.thumbnail != null) 'thumbnail': v.thumbnail,
        'position': nextPos,
      });
      nextPos++;
    }
    await batch.commit(noResult: true);

    await _db.update(
      'playlists',
      {
        'total_videos': nextPos,
        if (wasEmpty && toAdd.first.thumbnail != null)
          'thumbnail': toAdd.first.thumbnail,
      },
      where: 'id = ?',
      whereArgs: [playlistId],
    );
    return toAdd.length;
  }

  /// Removes one video from a playlist by its `playlist_videos.id`, then
  /// re-sequences the remaining positions to stay contiguous (0..n-1) and
  /// recomputes the cover: the new head's thumbnail, or NULL when the playlist
  /// is now empty (so the UI falls back to a placeholder). This is the FIFO
  /// "move the head pointer to the next video" behaviour, done with an ordered
  /// list rather than a linked list.
  Future<void> removeVideoFromPlaylist(int playlistId, int videoRowId) async {
    await _db.delete(
      'playlist_videos',
      where: 'id = ? AND playlist_id = ?',
      whereArgs: [videoRowId, playlistId],
    );
    final rows = await _db.query(
      'playlist_videos',
      where: 'playlist_id = ?',
      whereArgs: [playlistId],
      orderBy: 'position ASC',
    );
    // Re-sequence ascending so the UNIQUE(playlist_id, position) holds and there
    // are no gaps. Ascending order guarantees each lowered position is free.
    final batch = _db.batch();
    for (var i = 0; i < rows.length; i++) {
      if ((rows[i]['position'] as int) != i) {
        batch.update(
          'playlist_videos',
          {'position': i},
          where: 'id = ?',
          whereArgs: [rows[i]['id']],
        );
      }
    }
    await batch.commit(noResult: true);
    final cover = rows.isEmpty ? null : rows.first['thumbnail'] as String?;
    await _db.update(
      'playlists',
      {'total_videos': rows.length, 'thumbnail': cover},
      where: 'id = ?',
      whereArgs: [playlistId],
    );
  }

  /// Moves a video from one playlist to another (append to the destination),
  /// recomputing both covers via [removeVideoFromPlaylist] / [addVideoToPlaylist].
  Future<void> moveVideoToPlaylist({
    required int fromPlaylistId,
    required int toPlaylistId,
    required int videoRowId,
  }) async {
    final rows = await _db.query(
      'playlist_videos',
      where: 'id = ?',
      whereArgs: [videoRowId],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final v = PlaylistVideoRow.fromMap(rows.first);
    await removeVideoFromPlaylist(fromPlaylistId, videoRowId);
    await addVideoToPlaylist(
      toPlaylistId,
      sourceKey: v.youtubeVideoId,
      title: v.title,
      thumbnail: v.thumbnail,
    );
  }

  /// File path (or YouTube video id) of the head (position 0) video, or null
  /// for an empty playlist. Used to derive a cover for local playlists whose
  /// `thumbnail` column is empty because local video thumbnails are generated
  /// lazily rather than stored at scan time.
  Future<String?> firstVideoSourceKey(int playlistId) async {
    final rows = await _db.query(
      'playlist_videos',
      columns: ['youtube_video_id'],
      where: 'playlist_id = ?',
      whereArgs: [playlistId],
      orderBy: 'position ASC',
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['youtube_video_id'] as String?;
  }

  Future<PlaylistRow?> findById(int id) async {
    final rows = await _db.query(
      'playlists',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : PlaylistRow.fromMap(rows.first);
  }

  Future<PlaylistRow?> findByYoutubeId(String youtubePlaylistId) async {
    final rows = await _db.query(
      'playlists',
      where: 'youtube_playlist_id = ?',
      whereArgs: [youtubePlaylistId],
      limit: 1,
    );
    return rows.isEmpty ? null : PlaylistRow.fromMap(rows.first);
  }

  Future<void> deletePlaylist(int playlistId) async {
    await _db.delete('playlists', where: 'id = ?', whereArgs: [playlistId]);
  }
}

class PlaylistProgressRepository extends _BaseRepository {
  PlaylistProgressRepository([super.service]);

  /// Upserts progress for a playlist.
  Future<void> save(PlaylistProgressRow progress) async {
    final existing = await _db.query(
      'playlist_progress',
      where: 'playlist_id = ?',
      whereArgs: [progress.playlistId],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      await _db.update(
        'playlist_progress',
        progress.toMap(),
        where: 'playlist_id = ?',
        whereArgs: [progress.playlistId],
      );
    } else {
      await _db.insert('playlist_progress', progress.toMap());
    }
  }

  Future<PlaylistProgressRow?> forPlaylist(int playlistId) async {
    final rows = await _db.query(
      'playlist_progress',
      where: 'playlist_id = ?',
      whereArgs: [playlistId],
      limit: 1,
    );
    return rows.isEmpty ? null : PlaylistProgressRow.fromMap(rows.first);
  }

  Future<void> clear(int playlistId) async {
    await _db
        .delete('playlist_progress', where: 'playlist_id = ?', whereArgs: [playlistId]);
  }
}

// ---------------------------------------------------------------------------
// Playback preferences (per-video subtitle/audio choices)
// ---------------------------------------------------------------------------

class PlaybackPrefsRepository extends _BaseRepository {
  PlaybackPrefsRepository([super.service]);

  Future<PlaybackPrefsRow?> forVideo(int videoId) async {
    final rows = await _db.query(
      'playback_prefs',
      where: 'video_id = ?',
      whereArgs: [videoId],
      limit: 1,
    );
    return rows.isEmpty ? null : PlaybackPrefsRow.fromMap(rows.first);
  }

  /// Upserts the preferences row (one per video).
  Future<void> save(PlaybackPrefsRow prefs) {
    return _db.insert(
      'playback_prefs',
      prefs.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// All non-empty `subtitle_file` paths currently referenced by some video's
  /// preferences. Used to sweep the on-disk subtitle cache of files no video
  /// points to anymore (e.g. after a subtitle was replaced).
  Future<Set<String>> allReferencedSubtitlePaths() async {
    final rows = await _db.query(
      'playback_prefs',
      columns: ['subtitle_file'],
      where: 'subtitle_file IS NOT NULL AND subtitle_file != ?',
      whereArgs: [''],
    );
    return rows.map((r) => r['subtitle_file'] as String).toSet();
  }
}

/// A playlist with its videos.
class PlaylistWithVideos {
  const PlaylistWithVideos({
    required this.playlist,
    required this.videos,
  });

  final PlaylistRow playlist;
  final List<PlaylistVideoRow> videos;

  int? get playlistId => playlist.id;
  String get title => playlist.title;
  int get videoCount => videos.length;
}
