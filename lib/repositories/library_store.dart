import 'package:flutter/foundation.dart';

import '../models/db_models.dart';
import '../screens/screen_shared.dart';
import '../services/database_service.dart';
import 'app_repositories.dart';

/// High-level persistence facade used by the app shell.
///
/// It hides the repository wiring behind a few task-oriented methods so the UI
/// in `main.dart` works with [VideoItem]s and never touches SQL. Every feature
/// — Favorites, Recently Played, Watch Later and Continue Watching — works for
/// both LOCAL files and NETWORK (URL) videos.
///
/// The app is single-user, so there is no user concept: the tables are global.
class LibraryStore {
  LibraryStore({DatabaseService? service})
      : _videos = VideoRepository(service),
        _favorites = FavoriteRepository(service),
        _watchLater = WatchLaterRepository(service),
        _history = HistoryRepository(service),
        _continue = ContinueWatchingRepository(service),
        _prefs = PlaybackPrefsRepository(service);

  static LibraryStore? _instance;

  /// Global singleton instance, initialized at app startup.
  static LibraryStore get instance {
    if (_instance == null) {
      throw StateError('LibraryStore not initialized. Call setInstance() at startup.');
    }
    return _instance!;
  }

  /// Initialize the singleton instance (call once at app startup).
  static void setInstance(LibraryStore store) {
    _instance = store;
  }

  final VideoRepository _videos;
  final FavoriteRepository _favorites;
  final WatchLaterRepository _watchLater;
  final HistoryRepository _history;
  final ContinueWatchingRepository _continue;
  final PlaybackPrefsRepository _prefs;

  /// Kept for API symmetry with the previous store; nothing to seed now.
  Future<void> init() async {}

  // ---------------------------------------------------------------------------
  // Reactive change signals
  //
  // Each collection exposes a revision [ValueNotifier] that is bumped whenever
  // its contents change (add/remove). Screens listen to the relevant revision
  // and reload themselves, so a favorite/watch-later toggle anywhere in the app
  // reflects instantly without the user hitting Refresh. The value is an opaque
  // monotonically-increasing token — listeners react to the *change*, not the
  // number.
  // ---------------------------------------------------------------------------

  /// Bumped when the favorites set changes. Listen to reload Favorites lists.
  final ValueNotifier<int> favoritesRevision = ValueNotifier<int>(0);

  /// Bumped when the watch-later set changes. Listen to reload Watch Later.
  final ValueNotifier<int> watchLaterRevision = ValueNotifier<int>(0);

  void _bump(ValueNotifier<int> revision) => revision.value++;

  // ---------------------------------------------------------------------------
  // VideoItem <-> videos catalog mapping
  // ---------------------------------------------------------------------------

  /// Stable key for a video: the file path for local videos, the URL for
  /// network videos. The home screen stores the URL in [VideoItem.filePath] for
  /// network items, so `filePath` is the right key for both; `id` is a fallback.
  static String sourceKeyFor(VideoItem video) {
    return video.filePath ?? video.id;
  }

  static bool _isNetwork(VideoSourceType type) => type != VideoSourceType.local;

  /// Builds a catalog [VideoRow] from an in-memory [VideoItem], preserving the
  /// metadata the schema can hold so reloaded items keep duration/resolution/etc.
  static VideoRow _toRow(VideoItem video) {
    final network = _isNetwork(video.sourceType);
    final key = sourceKeyFor(video);
    return VideoRow(
      sourceKey: key,
      videoType: network ? VideoKind.network : VideoKind.local,
      sourcePlatform: network ? video.sourceType.name : null,
      title: video.displayName,
      filePath: network ? null : video.filePath,
      sourceUrl: network ? video.filePath : null,
      thumbnailPath: video.thumbnailPath,
      durationSeconds: video.durationSeconds,
      resolution: video.resolution,
      fileSize: video.fileSizeBytes,
      format: video.format,
    );
  }

  /// Reconstructs a [VideoItem] from a persisted [VideoRow]. Network items put
  /// the URL back into [VideoItem.filePath] because the player opens media from
  /// that field for both local files and URLs.
  ///
  /// [durationSecondsOverride] lets the caller supply a known duration (e.g.
  /// from the continue_watching table) when the video row itself lacks it.
  static VideoItem _toItem(
    VideoRow row, {
    double progress = 0.0,
    DateTime? lastPlayed,
    DateTime? lastWatched,
    DateTime? addedDate,
    int? durationSecondsOverride,
    bool completed = false,
  }) {
    final sourceType = row.isNetwork
        ? _sourceTypeFromName(row.sourcePlatform)
        : VideoSourceType.local;
    final path = row.filePath ?? row.sourceUrl;
    final durSecs = durationSecondsOverride ?? row.durationSeconds;
    return VideoItem(
      id: row.sourceKey,
      displayName: row.title,
      sourceType: sourceType,
      filePath: path,
      fileName: path == null ? null : _baseName(path),
      duration: durSecs != null ? _formatDuration(durSecs) : null,
      durationSeconds: durSecs,
      resolution: row.resolution,
      fileSizeBytes: row.fileSize,
      format: row.format,
      thumbnailPath: row.thumbnailPath,
      progress: progress,
      completed: completed,
      lastPlayed: lastPlayed,
      lastWatched: lastWatched,
      addedDate: addedDate,
      sourceDrive:
          (sourceType == VideoSourceType.local && path != null)
              ? extractDriveLetter(path)
              : null,
    );
  }

  static String _formatDuration(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    final s = seconds % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  static VideoSourceType _sourceTypeFromName(String? name) {
    if (name == null) return VideoSourceType.network;
    for (final t in VideoSourceType.values) {
      if (t.name == name) return t;
    }
    return VideoSourceType.network;
  }

  static String _baseName(String path) {
    final sep = path.contains('\\') ? '\\' : '/';
    final i = path.lastIndexOf(sep);
    return i == -1 ? path : path.substring(i + 1);
  }

  Future<int> _videoId(VideoItem video) =>
      _videos.upsertBySourceKey(_toRow(video));

  // ---------------------------------------------------------------------------
  // Favorites (Local + Network)
  // ---------------------------------------------------------------------------

  Future<List<VideoItem>> loadFavorites() async {
    final rows = await _favorites.videos();
    return _withResumeProgress(rows);
  }

  /// Maps catalog rows to items with their continue-watching progress attached,
  /// so list cards can show the resume position bar (same data Recently Played
  /// uses). Videos with no resume entry keep progress 0. [addedAt] optionally
  /// supplies per-video "saved on" timestamps (Watch Later's added-date label).
  Future<List<VideoItem>> _withResumeProgress(
    List<VideoRow> rows, {
    Map<int, DateTime>? addedAt,
  }) async {
    final cwMap = await _continue.progressByVideoId();
    return rows.map((r) {
      final cw = r.id == null ? null : cwMap[r.id];
      return _toItem(
        r,
        progress: cw != null ? (cw.progress / 100).clamp(0.0, 1.0) : 0.0,
        durationSecondsOverride: cw?.durationSeconds,
        addedDate: r.id == null ? null : addedAt?[r.id],
      );
    }).toList();
  }

  Future<void> addFavorite(VideoItem video) async {
    final id = await _videoId(video);
    await _favorites.add(id);
    _bump(favoritesRevision);
  }

  Future<void> removeFavorite(VideoItem video) async {
    final row = await _videos.findBySourceKey(sourceKeyFor(video));
    if (row?.id != null) await _favorites.remove(row!.id!);
    _bump(favoritesRevision);
  }

  // ---------------------------------------------------------------------------
  // Watch Later (now persisted, Local + Network)
  // ---------------------------------------------------------------------------

  Future<List<VideoItem>> loadWatchLater() async {
    final rows = await _watchLater.videos();
    final addedAt = await _watchLater.addedAtByVideoId();
    return _withResumeProgress(rows, addedAt: addedAt);
  }

  Future<void> addWatchLater(VideoItem video) async {
    final id = await _videoId(video);
    await _watchLater.add(id);
    _bump(watchLaterRevision);
  }

  Future<void> removeWatchLater(VideoItem video) async {
    final row = await _videos.findBySourceKey(sourceKeyFor(video));
    if (row?.id != null) await _watchLater.remove(row!.id!);
    _bump(watchLaterRevision);
  }

  // ---------------------------------------------------------------------------
  // Recently Played (playback_history)
  // ---------------------------------------------------------------------------

  /// Loads playback history. Pass [VideoSourceType.network] (any non-local type)
  /// to get only network history for the "Network" tab.
  ///
  /// Items that have an in-progress continue_watching entry are returned with
  /// real progress (0–1) and duration so the history screen can display them
  /// correctly and the resume dialog can show the right timestamp.
  Future<List<VideoItem>> loadRecentlyPlayed({VideoSourceType? sourceType}) async {
    final typeFilter = sourceType == null
        ? null
        : (_isNetwork(sourceType) ? VideoKind.network : VideoKind.local);
    final rows = await _history.videos(videoType: typeFilter);
    final playedAt = await _history.playedAtByVideoId();
    final cwMap = await _continue.progressByVideoId();
    final completedIds = await _history.completedVideoIds();
    return rows.map((r) {
      final when = r.id == null ? null : playedAt[r.id];
      final cw = r.id == null ? null : cwMap[r.id];
      final progressFraction = cw != null ? (cw.progress / 100).clamp(0.0, 1.0) : 0.0;
      final durOverride = cw?.durationSeconds;
      // Completed only when finished AND not currently mid-rewatch (an active
      // continue_watching row takes precedence and shows live %).
      final isCompleted = cw == null && r.id != null && completedIds.contains(r.id);
      return _toItem(
        r,
        progress: progressFraction,
        lastPlayed: when,
        lastWatched: when,
        durationSecondsOverride: durOverride,
        completed: isCompleted,
      );
    }).toList();
  }

  Future<void> recordPlayback(VideoItem video) async {
    final id = await _videoId(video);
    await _history.record(id);
  }

  /// Re-upserts the catalog row for [video] with whatever metadata is now known
  /// (real title, thumbnail, duration). Keyed on source_key, so it overwrites
  /// the fallback row written at play time without duplicating it. `toMap` only
  /// emits non-null optional fields, so a partial update never nulls existing
  /// columns. Used when background enrichment resolves a network video's title.
  Future<void> persistMetadata(VideoItem video) => _videoId(video);

  Future<void> clearHistory() => _history.clear();

  // ---------------------------------------------------------------------------
  // Continue Watching (resume position)
  // ---------------------------------------------------------------------------

  Future<List<VideoItem>> loadContinueWatching() async {
    final entries = await _continue.entries();
    return entries
        .map((e) => _toItem(
              e.video,
              progress: (e.progress.progress / 100).clamp(0.0, 1.0),
              lastWatched: e.progress.lastWatched?.toLocal(),
            ))
        .toList();
  }

  /// Persists the resume position for [video]. A near-complete video
  /// (>= 95%) is treated as finished and its resume row is cleared.
  Future<void> saveProgress(
    VideoItem video, {
    required int positionSeconds,
    required int durationSeconds,
  }) async {
    if (durationSeconds <= 0) return;
    final id = await _videoId(video);
    final percent = (positionSeconds / durationSeconds * 100).clamp(0.0, 100.0);
    if (percent >= 95) {
      // Finished: drop the resume row and flag it completed so History can show
      // "Completed" rather than a misleading 0%.
      await _continue.clear(id);
      await _history.markCompleted(id);
      return;
    }
    await _continue.save(ContinueWatchingRow(
      videoId: id,
      positionSeconds: positionSeconds,
      durationSeconds: durationSeconds,
      progress: percent,
    ));
  }

  /// Resume position in seconds for [video], or null if none stored.
  Future<int?> resumePosition(VideoItem video) async {
    final row = await _videos.findBySourceKey(sourceKeyFor(video));
    if (row?.id == null) return null;
    final cw = await _continue.forVideo(row!.id!);
    return cw?.positionSeconds;
  }

  Future<void> clearProgress(VideoItem video) async {
    final row = await _videos.findBySourceKey(sourceKeyFor(video));
    if (row?.id != null) await _continue.clear(row!.id!);
  }

  // ---------------------------------------------------------------------------
  // Per-video subtitle / audio preferences (Tasks 16 & 14)
  // ---------------------------------------------------------------------------

  /// Saved subtitle/audio preferences for [video], or null if none stored.
  Future<PlaybackPrefsRow?> loadPlaybackPrefs(VideoItem video) async {
    final row = await _videos.findBySourceKey(sourceKeyFor(video));
    if (row?.id == null) return null;
    return _prefs.forVideo(row!.id!);
  }

  /// Persists the chosen subtitle file/offset/settings and audio track for
  /// [video] so they can be restored on the next resume.
  Future<void> savePlaybackPrefs(
    VideoItem video, {
    String? subtitleFile,
    int subtitleOffsetMs = 0,
    String? subtitleSettings,
    String? audioTrackId,
  }) async {
    final id = await _videoId(video);
    await _prefs.save(PlaybackPrefsRow(
      videoId: id,
      subtitleFile: subtitleFile,
      subtitleOffsetMs: subtitleOffsetMs,
      subtitleSettings: subtitleSettings,
      audioTrackId: audioTrackId,
    ));
  }
}
