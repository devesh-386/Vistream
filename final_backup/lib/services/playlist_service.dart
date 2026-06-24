import 'dart:convert';
import 'dart:io';

import '../models/db_models.dart';
import '../repositories/app_repositories.dart';

/// Standard YouTube thumbnail URL for a video id. `hqdefault` exists for every
/// public video, so it's a safe derived value when yt-dlp omits a thumbnail.
String youtubeThumb(String videoId) =>
    'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';

/// True if [listId] is a YouTube Mix / radio playlist (ids start with `RD`,
/// e.g. `RD`, `RDMM`, `RDEM`, `RDCLAK`). These are auto-generated, personalized,
/// effectively-infinite radios — yt-dlp can only return a generic approximation,
/// never the exact sequence the browser shows.
bool isYouTubeMix(String? listId) =>
    listId != null && listId.startsWith('RD');

/// Appends an honest "(approximate mix)" suffix to a Mix's title so the user
/// knows the imported list won't match YouTube's personalized sequence.
String mixApproximateLabel(String title) {
  final base = title.trim().isEmpty ? 'Mix' : title.trim();
  return base.toLowerCase().contains('approximate')
      ? base
      : '$base (approximate mix)';
}

/// Extracts YouTube playlist ID from common playlist URLs.
String? extractPlaylistId(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return null;

  // Handle youtube.com/playlist?list=...
  final list = uri.queryParameters['list'];
  if (list != null && list.isNotEmpty) return list;

  // Handle youtu.be/watch?v=...&list=...
  if (uri.host.contains('youtu.be') || uri.host.contains('youtube.com')) {
    final queryList = uri.queryParameters['list'];
    if (queryList != null && queryList.isNotEmpty) return queryList;
  }

  return null;
}

/// Fetches YouTube playlist metadata and videos.
class PlaylistService {
  PlaylistService({
    PlaylistRepository? playlistRepo,
    PlaylistProgressRepository? progressRepo,
  })  : _playlistRepo = playlistRepo ?? PlaylistRepository(),
        _progressRepo = progressRepo ?? PlaylistProgressRepository();

  final PlaylistRepository _playlistRepo;
  final PlaylistProgressRepository _progressRepo;

  /// Fetches and imports a YouTube playlist from the given URL.
  /// Returns the imported [PlaylistRow] with all videos stored.
  Future<PlaylistWithVideos> importPlaylist(String url) async {
    final playlistId = extractPlaylistId(url);
    if (playlistId == null || playlistId.isEmpty) {
      throw PlaylistException('Invalid YouTube playlist URL.');
    }

    // Always re-fetch so re-pasting a URL refreshes titles/thumbnails. The
    // upsert below updates the existing row rather than creating a duplicate.
    final ytdlp = _YtDlpPlaylistFetcher();
    final info = await ytdlp.fetchPlaylist(url);

    // Never persist a ghost playlist with no videos (e.g. a Mix or private list
    // yt-dlp couldn't expand) — that was the "empty 0-video playlist" bug.
    if (info.videos.isEmpty) {
      throw PlaylistException('No videos found in this playlist.');
    }

    // Store playlist and videos. Mixes get an honest "(approximate)" label.
    final mix = isYouTubeMix(info.playlistId);
    final playlist = PlaylistRow(
      youtubePlaylistId: info.playlistId,
      title: mix ? mixApproximateLabel(info.title) : info.title,
      thumbnail: info.thumbnail,
      totalVideos: info.videos.length,
    );
    final playlistDbId = await _playlistRepo.upsertPlaylist(playlist);

    final videoRows = <PlaylistVideoRow>[];
    for (int i = 0; i < info.videos.length; i++) {
      final v = info.videos[i];
      videoRows.add(
        PlaylistVideoRow(
          playlistId: playlistDbId,
          youtubeVideoId: v.youtubeVideoId,
          title: v.title,
          thumbnail: v.thumbnail,
          position: i,
        ),
      );
    }

    await _playlistRepo.insertPlaylistVideos(playlistDbId, videoRows);

    // Create initial progress tracking.
    final progress = PlaylistProgressRow(
      playlistId: playlistDbId,
      currentVideoId: videoRows.isNotEmpty ? null : null,
      playbackPosition: 0,
    );
    await _progressRepo.save(progress);

    return PlaylistWithVideos(
      playlist: playlist.copyWith(id: playlistDbId),
      videos: videoRows,
    );
  }

  /// Gets a playlist with its videos and progress.
  Future<PlaylistWithProgress?> getPlaylist(int playlistId) async {
    final data = await _playlistRepo.getPlaylistWithVideos(playlistId);
    if (data == null) return null;

    final progress = await _progressRepo.forPlaylist(playlistId);
    return PlaylistWithProgress(
      playlist: data.playlist,
      videos: data.videos,
      progress: progress,
    );
  }

  /// Saves playback progress for a playlist.
  Future<void> saveProgress(int playlistId, int currentVideoIndex, int positionSeconds) async {
    final progress = PlaylistProgressRow(
      playlistId: playlistId,
      currentVideoId: null,
      playbackPosition: positionSeconds,
    );
    await _progressRepo.save(progress);
  }

  /// Streams a YouTube playlist: emits the playlist info, then each video as
  /// yt-dlp discovers it (so a sidebar can populate live instead of waiting for
  /// the whole list). Everything is persisted to the DB at the end so the
  /// playlist also appears on the Playlists page.
  ///
  /// [onPlaylistInfo] fires once with the stored playlist row (with its db id);
  /// [onVideo] fires per video with the row and its 0-based position.
  Future<void> importPlaylistStreaming(
    String url, {
    required void Function(PlaylistRow playlist) onPlaylistInfo,
    required void Function(PlaylistVideoRow video, int index) onVideo,
  }) async {
    final listId = extractPlaylistId(url);
    if (listId == null || listId.isEmpty) {
      throw PlaylistException('Invalid YouTube playlist URL.');
    }

    final fetcher = _YtDlpPlaylistFetcher();
    int dbId = -1;
    PlaylistRow? plRow;
    final videoRows = <PlaylistVideoRow>[];

    await fetcher.streamPlaylist(
      url,
      onInfo: (playlistId, title) async {
        final effectiveId = playlistId.isEmpty ? listId : playlistId;
        final mix = isYouTubeMix(effectiveId);
        final baseTitle = title.isEmpty ? 'Playlist' : title;
        plRow = PlaylistRow(
          youtubePlaylistId: effectiveId,
          title: mix ? mixApproximateLabel(baseTitle) : baseTitle,
          sourceType: PlaylistKind.youtube,
        );
        dbId = await _playlistRepo.upsertPlaylist(plRow!);
        // Clear any previous videos so a refresh re-imports cleanly.
        await _playlistRepo.insertPlaylistVideos(dbId, const []);
        onPlaylistInfo(plRow!.copyWith(id: dbId));
      },
      onVideo: (videoId, title, index) async {
        final row = PlaylistVideoRow(
          playlistId: dbId,
          youtubeVideoId: videoId,
          title: title,
          thumbnail: youtubeThumb(videoId),
          position: index,
        );
        videoRows.add(row);
        onVideo(row, index);
      },
    );

    if (dbId < 0) {
      throw PlaylistException('Could not read this playlist.');
    }

    // Defensive: if the row was created but no videos materialized, remove it so
    // no empty 0-video playlist is left behind.
    if (videoRows.isEmpty) {
      await _playlistRepo.deletePlaylist(dbId);
      throw PlaylistException('No videos found in this playlist.');
    }

    // Persist the full list + cover thumbnail + reset progress.
    await _playlistRepo.insertPlaylistVideos(dbId, videoRows);
    await _playlistRepo.upsertPlaylist(
      plRow!.copyWith(
        id: dbId,
        totalVideos: videoRows.length,
        thumbnail: videoRows.isNotEmpty ? videoRows.first.thumbnail : null,
      ),
    );
    await _progressRepo.save(
      PlaylistProgressRow(playlistId: dbId, playbackPosition: 0),
    );
  }

  /// Lists all imported playlists.
  Future<List<PlaylistRow>> listPlaylists() {
    return _playlistRepo.listAll();
  }

  /// Deletes a playlist and all its progress data.
  Future<void> deletePlaylist(int playlistId) async {
    await _progressRepo.clear(playlistId);
    await _playlistRepo.deletePlaylist(playlistId);
  }
}

/// Data model for yt-dlp playlist fetch result.
class _PlaylistInfo {
  const _PlaylistInfo({
    required this.playlistId,
    required this.title,
    this.thumbnail,
    required this.videos,
  });

  final String playlistId;
  final String title;
  final String? thumbnail;
  final List<_PlaylistVideoInfo> videos;
}

class _PlaylistVideoInfo {
  const _PlaylistVideoInfo({
    required this.youtubeVideoId,
    required this.title,
    this.thumbnail,
  });

  final String youtubeVideoId;
  final String title;
  final String? thumbnail;
}

/// Fetches playlist metadata using yt-dlp.
class _YtDlpPlaylistFetcher {
  static String _ytDlpPath() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final bundled = '$exeDir\\yt-dlp.exe';
    if (File(bundled).existsSync()) return bundled;
    return 'yt-dlp';
  }

  /// Streams a playlist's entries as yt-dlp discovers them, line by line.
  ///
  /// A single `--flat-playlist` call prints one tab-delimited line per video:
  /// `playlist_id \t playlist_title \t video_id \t video_title`. Reading via
  /// [Process.start] lets the caller react per video instead of waiting for the
  /// whole list (which `Process.run` would). Callbacks may be async and are
  /// awaited in order, so DB writes stay sequential.
  Future<void> streamPlaylist(
    String url, {
    required Future<void> Function(String playlistId, String title) onInfo,
    required Future<void> Function(String videoId, String title, int index)
        onVideo,
  }) async {
    final process = await Process.start(
      _ytDlpPath(),
      [
        '--no-warnings',
        '--skip-download',
        '--flat-playlist',
        '--print',
        '%(playlist_id)s\t%(playlist_title)s\t%(id)s\t%(title)s',
        '--extractor-retries',
        '0',
        '--socket-timeout',
        '30',
        url,
      ],
      runInShell: false,
    );

    var index = 0;
    var infoSent = false;
    await process.stdout
        // yt-dlp prints UTF-8 (titles often contain non-ASCII text and emoji).
        // Decode leniently so a single stray byte can't throw a FormatException
        // and abort the stream after only a couple of videos.
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .asyncMap((line) async {
      final l = line.trim();
      if (l.isEmpty) return;
      final parts = l.split('\t');
      if (parts.length < 4) return;
      final plId = parts[0];
      final plTitle = parts[1];
      final vid = parts[2];
      final vtitle = parts[3];
      if (vid.isEmpty || vid == 'NA') return;
      if (!infoSent) {
        infoSent = true;
        await onInfo(plId == 'NA' ? '' : plId, plTitle == 'NA' ? '' : plTitle);
      }
      await onVideo(vid, vtitle.isEmpty ? vid : vtitle, index);
      index++;
    }).drain();

    final exitCode = await process.exitCode;
    if (exitCode != 0 && index == 0) {
      final err = await process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      throw PlaylistException(
          err.trim().isNotEmpty ? err.trim() : 'Failed to fetch playlist');
    }
  }

  /// Fetches all videos in a playlist.
  Future<_PlaylistInfo> fetchPlaylist(String playlistUrl) async {
    final ytdlp = _ytDlpPath();

    // Fetch playlist info: ID, title, thumbnail.
    final infoResult = await Process.run(
      ytdlp,
      [
        '--no-warnings',
        '--skip-download',
        '--print',
        '%(playlist_id)s',
        '--print',
        '%(playlist_title)s',
        '--print',
        '%(playlist_thumbnail)s',
        '--extractor-retries',
        '0',
        '--socket-timeout',
        '30',
        playlistUrl,
      ],
      runInShell: false,
      // yt-dlp emits UTF-8; decode leniently so non-ASCII titles/emoji come
      // through correctly and a stray byte never throws a FormatException.
      stdoutEncoding: const Utf8Codec(allowMalformed: true),
      stderrEncoding: const Utf8Codec(allowMalformed: true),
    );

    if (infoResult.exitCode != 0) {
      final err = (infoResult.stderr as String).trim();
      throw PlaylistException(
          err.isNotEmpty ? err : 'Failed to fetch playlist info');
    }

    final infoLines =
        (infoResult.stdout as String).split('\n').map((l) => l.trim()).toList();
    final playlistId = infoLines.isNotEmpty ? infoLines[0] : '';
    final playlistTitle = infoLines.length > 1 ? infoLines[1] : 'Untitled';
    final playlistThumbnail = infoLines.length > 2 ? infoLines[2] : null;

    if (playlistId.isEmpty) {
      throw PlaylistException('Could not extract playlist ID');
    }

    // Fetch all videos: ID, title, thumbnail.
    final videosResult = await Process.run(
      ytdlp,
      [
        '--no-warnings',
        '--skip-download',
        '--flat-playlist',
        '--print',
        '%(id)s',
        '--print',
        '%(title)s',
        '--print',
        '%(thumbnail)s',
        '--extractor-retries',
        '0',
        '--socket-timeout',
        '30',
        playlistUrl,
      ],
      runInShell: false,
      stdoutEncoding: const Utf8Codec(allowMalformed: true),
      stderrEncoding: const Utf8Codec(allowMalformed: true),
    );

    if (videosResult.exitCode != 0) {
      final err = (videosResult.stderr as String).trim();
      throw PlaylistException(
          err.isNotEmpty ? err : 'Failed to fetch playlist videos');
    }

    // Parse video lines: groups of 3 (ID, title, thumbnail). yt-dlp emits
    // exactly one line per --print (printing "NA" for unknown fields), so the
    // lines must be grouped positionally WITHOUT dropping blanks — filtering
    // empty lines first would shift every following field out of alignment and
    // corrupt the rest of the list. Only the trailing newline's empty tail is
    // trimmed; per-field emptiness is handled below.
    final rawLines =
        (videosResult.stdout as String).split('\n').map((l) => l.trim()).toList();
    while (rawLines.isNotEmpty && rawLines.last.isEmpty) {
      rawLines.removeLast();
    }
    final videoLines = rawLines;

    final videos = <_PlaylistVideoInfo>[];
    for (int i = 0; i < videoLines.length; i += 3) {
      final id = i < videoLines.length ? videoLines[i] : null;
      final title = i + 1 < videoLines.length ? videoLines[i + 1] : null;
      final thumbnail = i + 2 < videoLines.length ? videoLines[i + 2] : null;

      if (id != null && id.isNotEmpty && title != null && title.isNotEmpty) {
        final cleanThumb =
            (thumbnail == null || thumbnail == 'NA' || !thumbnail.startsWith('http'))
                ? null
                : thumbnail;
        videos.add(
          _PlaylistVideoInfo(
            youtubeVideoId: id,
            title: title,
            // --flat-playlist omits per-video thumbnails (prints "NA"), so
            // derive the standard YouTube thumbnail URL from the video id.
            thumbnail: cleanThumb ?? youtubeThumb(id),
          ),
        );
      }
    }

    final cleanPlaylistThumb = (playlistThumbnail == null ||
            playlistThumbnail == 'NA' ||
            !playlistThumbnail.startsWith('http'))
        ? null
        : playlistThumbnail;

    return _PlaylistInfo(
      playlistId: playlistId,
      title: playlistTitle,
      // Fall back to the first video's thumbnail for the playlist cover.
      thumbnail: cleanPlaylistThumb ??
          (videos.isNotEmpty ? videos.first.thumbnail : null),
      videos: videos,
    );
  }
}

class PlaylistException implements Exception {
  const PlaylistException(this.message);
  final String message;

  @override
  String toString() => 'PlaylistException: $message';
}

/// Playlist with progress tracking.
class PlaylistWithProgress {
  const PlaylistWithProgress({
    required this.playlist,
    required this.videos,
    this.progress,
  });

  final PlaylistRow playlist;
  final List<PlaylistVideoRow> videos;
  final PlaylistProgressRow? progress;

  int? get playlistId => playlist.id;
  String get title => playlist.title;
  int get videoCount => videos.length;
  int get currentVideoIndex =>
      progress?.currentVideoId != null
          ? videos.indexWhere((v) => v.id == progress!.currentVideoId)
          : 0;
}
