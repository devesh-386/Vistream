/// Data models that mirror the SQLite schema of `vistream.db`
/// (version 2 — video-centric).
///
/// Every model is immutable and provides `toMap()` / `fromMap()` for
/// serialization to and from `sqflite` rows. Following the project's existing
/// style (see `screen_shared.dart`), all related models are grouped in a single
/// file rather than scattered across many one-class files.
library;

/// Discriminator stored in `videos.video_type`.
class VideoKind {
  const VideoKind._();

  static const String local = 'LOCAL';
  static const String network = 'NETWORK';
}

/// Row of the `videos` table — the catalog entry for any video (LOCAL file or
/// NETWORK/URL) the app has interacted with.
///
/// [sourceKey] is the natural key used for upserts: the absolute file path for
/// local videos and the source URL for network videos.
class VideoRow {
  const VideoRow({
    this.id,
    required this.sourceKey,
    required this.videoType,
    this.sourcePlatform,
    required this.title,
    this.filePath,
    this.sourceUrl,
    this.thumbnailPath,
    this.durationSeconds,
    this.resolution,
    this.fileSize,
    this.format,
    this.createdAt,
  });

  factory VideoRow.fromMap(Map<String, Object?> map) {
    return VideoRow(
      id: map['id'] as int?,
      sourceKey: map['source_key'] as String,
      videoType: map['video_type'] as String,
      sourcePlatform: map['source_platform'] as String?,
      title: map['title'] as String,
      filePath: map['file_path'] as String?,
      sourceUrl: map['source_url'] as String?,
      thumbnailPath: map['thumbnail_path'] as String?,
      durationSeconds: map['duration_seconds'] as int?,
      resolution: map['resolution'] as String?,
      fileSize: map['file_size'] as int?,
      format: map['format'] as String?,
      createdAt: map['created_at'] == null
          ? null
          : DateTime.tryParse(map['created_at'] as String),
    );
  }

  final int? id;
  final String sourceKey;

  /// One of [VideoKind.local] / [VideoKind.network].
  final String videoType;

  /// For network videos: youtube/instagram/facebook/vimeo/hls/etc. Null local.
  final String? sourcePlatform;
  final String title;
  final String? filePath;
  final String? sourceUrl;
  final String? thumbnailPath;
  final int? durationSeconds;
  final String? resolution;
  final int? fileSize;
  final String? format;
  final DateTime? createdAt;

  bool get isNetwork => videoType == VideoKind.network;

  Map<String, Object?> toMap() {
    return {
      if (id != null) 'id': id,
      'source_key': sourceKey,
      'video_type': videoType,
      // Nullable metadata fields are only included when known so that UPDATE
      // operations never overwrite previously-stored values with null.
      if (sourcePlatform != null) 'source_platform': sourcePlatform,
      'title': title,
      if (filePath != null) 'file_path': filePath,
      if (sourceUrl != null) 'source_url': sourceUrl,
      if (thumbnailPath != null) 'thumbnail_path': thumbnailPath,
      if (durationSeconds != null) 'duration_seconds': durationSeconds,
      if (resolution != null) 'resolution': resolution,
      if (fileSize != null) 'file_size': fileSize,
      if (format != null) 'format': format,
      // Let SQLite's DEFAULT CURRENT_TIMESTAMP populate when null.
      if (createdAt != null) 'created_at': createdAt!.toUtc().toIso8601String(),
    };
  }

  VideoRow copyWith({int? id}) {
    return VideoRow(
      id: id ?? this.id,
      sourceKey: sourceKey,
      videoType: videoType,
      sourcePlatform: sourcePlatform,
      title: title,
      filePath: filePath,
      sourceUrl: sourceUrl,
      thumbnailPath: thumbnailPath,
      durationSeconds: durationSeconds,
      resolution: resolution,
      fileSize: fileSize,
      format: format,
      createdAt: createdAt,
    );
  }
}

/// Row of `playback_history` joined conceptually to its [VideoRow].
class PlaybackHistoryRow {
  const PlaybackHistoryRow({
    required this.videoId,
    this.playedAt,
    this.playCount = 1,
  });

  factory PlaybackHistoryRow.fromMap(Map<String, Object?> map) {
    return PlaybackHistoryRow(
      videoId: map['video_id'] as int,
      playedAt: map['played_at'] == null
          ? null
          : DateTime.tryParse(map['played_at'] as String),
      playCount: map['play_count'] as int? ?? 1,
    );
  }

  final int videoId;
  final DateTime? playedAt;
  final int playCount;
}

/// Row of `continue_watching` — resume position for a video.
class ContinueWatchingRow {
  const ContinueWatchingRow({
    required this.videoId,
    required this.positionSeconds,
    required this.durationSeconds,
    required this.progress,
    this.lastWatched,
  });

  factory ContinueWatchingRow.fromMap(Map<String, Object?> map) {
    return ContinueWatchingRow(
      videoId: map['video_id'] as int,
      positionSeconds: map['position_seconds'] as int? ?? 0,
      durationSeconds: map['duration_seconds'] as int? ?? 0,
      progress: (map['progress'] as num?)?.toDouble() ?? 0,
      lastWatched: map['last_watched'] == null
          ? null
          : DateTime.tryParse(map['last_watched'] as String),
    );
  }

  final int videoId;
  final int positionSeconds;
  final int durationSeconds;

  /// Percentage watched, 0..100.
  final double progress;
  final DateTime? lastWatched;

  Map<String, Object?> toMap() {
    return {
      'video_id': videoId,
      'position_seconds': positionSeconds,
      'duration_seconds': durationSeconds,
      'progress': progress,
      if (lastWatched != null)
        'last_watched': lastWatched!.toUtc().toIso8601String(),
    };
  }
}

// ---------------------------------------------------------------------------
// Playlists (v3 = YouTube; v4 adds local playlists via source_type)
// ---------------------------------------------------------------------------

/// Discriminator stored in `playlists.source_type`.
class PlaylistKind {
  const PlaylistKind._();

  static const String youtube = 'YOUTUBE';
  static const String local = 'LOCAL';
}

/// Row of `playlists` — a YouTube import or a user-created local playlist.
///
/// For YouTube playlists [youtubePlaylistId] is the real list id. For local
/// playlists it is a synthetic key (`local:<title>:<timestamp>`) so the UNIQUE
/// constraint still holds without a real YouTube id.
class PlaylistRow {
  const PlaylistRow({
    this.id,
    required this.youtubePlaylistId,
    required this.title,
    this.thumbnail,
    this.totalVideos,
    this.sourceType = PlaylistKind.youtube,
    this.createdAt,
    this.updatedAt,
  });

  factory PlaylistRow.fromMap(Map<String, Object?> map) {
    return PlaylistRow(
      id: map['id'] as int?,
      youtubePlaylistId: map['youtube_playlist_id'] as String,
      title: map['title'] as String,
      thumbnail: map['thumbnail'] as String?,
      totalVideos: map['total_videos'] as int?,
      sourceType: (map['source_type'] as String?) ?? PlaylistKind.youtube,
      createdAt: map['created_at'] == null
          ? null
          : DateTime.tryParse(map['created_at'] as String),
      updatedAt: map['updated_at'] == null
          ? null
          : DateTime.tryParse(map['updated_at'] as String),
    );
  }

  final int? id;
  final String youtubePlaylistId;
  final String title;
  final String? thumbnail;
  final int? totalVideos;

  /// One of [PlaylistKind.youtube] / [PlaylistKind.local].
  final String sourceType;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get isLocal => sourceType == PlaylistKind.local;

  Map<String, Object?> toMap() {
    return {
      if (id != null) 'id': id,
      'youtube_playlist_id': youtubePlaylistId,
      'title': title,
      if (thumbnail != null) 'thumbnail': thumbnail,
      if (totalVideos != null) 'total_videos': totalVideos,
      'source_type': sourceType,
      if (createdAt != null) 'created_at': createdAt!.toUtc().toIso8601String(),
      if (updatedAt != null) 'updated_at': updatedAt!.toUtc().toIso8601String(),
    };
  }

  PlaylistRow copyWith({int? id, int? totalVideos, String? thumbnail}) {
    return PlaylistRow(
      id: id ?? this.id,
      youtubePlaylistId: youtubePlaylistId,
      title: title,
      thumbnail: thumbnail ?? this.thumbnail,
      totalVideos: totalVideos ?? this.totalVideos,
      sourceType: sourceType,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

/// Row of `playlist_videos` — a video in a playlist.
class PlaylistVideoRow {
  const PlaylistVideoRow({
    this.id,
    required this.playlistId,
    required this.youtubeVideoId,
    required this.title,
    this.thumbnail,
    required this.position,
  });

  factory PlaylistVideoRow.fromMap(Map<String, Object?> map) {
    return PlaylistVideoRow(
      id: map['id'] as int?,
      playlistId: map['playlist_id'] as int,
      youtubeVideoId: map['youtube_video_id'] as String,
      title: map['title'] as String,
      thumbnail: map['thumbnail'] as String?,
      position: map['position'] as int,
    );
  }

  final int? id;
  final int playlistId;
  final String youtubeVideoId;
  final String title;
  final String? thumbnail;
  final int position;

  Map<String, Object?> toMap() {
    return {
      if (id != null) 'id': id,
      'playlist_id': playlistId,
      'youtube_video_id': youtubeVideoId,
      'title': title,
      if (thumbnail != null) 'thumbnail': thumbnail,
      'position': position,
    };
  }
}

/// Row of `playlist_progress` — resume state for a playlist.
class PlaylistProgressRow {
  const PlaylistProgressRow({
    this.id,
    required this.playlistId,
    this.currentVideoId,
    required this.playbackPosition,
    this.lastOpened,
  });

  factory PlaylistProgressRow.fromMap(Map<String, Object?> map) {
    return PlaylistProgressRow(
      id: map['id'] as int?,
      playlistId: map['playlist_id'] as int,
      currentVideoId: map['current_video_id'] as int?,
      playbackPosition: map['playback_position'] as int? ?? 0,
      lastOpened: map['last_opened'] == null
          ? null
          : DateTime.tryParse(map['last_opened'] as String),
    );
  }

  final int? id;
  final int playlistId;
  final int? currentVideoId;
  final int playbackPosition;
  final DateTime? lastOpened;

  Map<String, Object?> toMap() {
    return {
      if (id != null) 'id': id,
      'playlist_id': playlistId,
      if (currentVideoId != null) 'current_video_id': currentVideoId,
      'playback_position': playbackPosition,
      if (lastOpened != null) 'last_opened': lastOpened!.toUtc().toIso8601String(),
    };
  }
}

/// Row of `playback_prefs` — per-video subtitle/audio choices (Tasks 16 & 14).
class PlaybackPrefsRow {
  const PlaybackPrefsRow({
    required this.videoId,
    this.subtitleFile,
    this.subtitleOffsetMs = 0,
    this.subtitleSettings,
    this.audioTrackId,
  });

  factory PlaybackPrefsRow.fromMap(Map<String, Object?> map) {
    return PlaybackPrefsRow(
      videoId: map['video_id'] as int,
      subtitleFile: map['subtitle_file'] as String?,
      subtitleOffsetMs: map['subtitle_offset_ms'] as int? ?? 0,
      subtitleSettings: map['subtitle_settings'] as String?,
      audioTrackId: map['audio_track_id'] as String?,
    );
  }

  final int videoId;
  final String? subtitleFile;
  final int subtitleOffsetMs;
  final String? subtitleSettings;
  final String? audioTrackId;

  Map<String, Object?> toMap() {
    return {
      'video_id': videoId,
      'subtitle_file': subtitleFile,
      'subtitle_offset_ms': subtitleOffsetMs,
      'subtitle_settings': subtitleSettings,
      'audio_track_id': audioTrackId,
    };
  }
}
