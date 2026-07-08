import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

/// Notification emitted when a thumbnail becomes available.
class ThumbnailUpdate {
  const ThumbnailUpdate({required this.videoPath, required this.thumbnailPath});

  final String videoPath;
  final String thumbnailPath;
}

/// Service that extracts video thumbnails using FFmpeg CLI, caches them on
/// disk, and provides an async API for the UI to request/listen for thumbnails.
///
/// Thumbnails are stored as JPEG files in the OS cache directory under
/// `video_thumbnails/`, named by SHA-1 hash of the video file path.
class ThumbnailService {
  /// `ThumbnailService()` always returns the same shared instance. Every
  /// caller (the main library grid via DI, and playlist cover/row widgets
  /// that call `ThumbnailService()` directly) shares one in-memory cache and
  /// one concurrency queue — previously each ad-hoc `ThumbnailService()` call
  /// created its own independent queue, so e.g. a grid of uncovered local
  /// playlists could spin up several times the intended `_maxConcurrent`
  /// FFmpeg/mpv processes at once.
  factory ThumbnailService() => _instance;

  ThumbnailService._internal();

  static final ThumbnailService _instance = ThumbnailService._internal();

  /// Maximum concurrent FFmpeg processes.
  static const int _maxConcurrent = 4;

  /// In-memory cache: video path → thumbnail path.
  final Map<String, String> _memoryCache = {};

  /// Pending requests: video path → list of completers waiting for the result.
  final Map<String, List<Completer<String?>>> _pending = {};

  /// Queue of video paths waiting to be processed.
  final List<String> _queue = [];

  /// Number of currently running FFmpeg processes.
  int _runningCount = 0;

  /// Stream controller for thumbnail availability notifications.
  final StreamController<ThumbnailUpdate> _updateController =
      StreamController<ThumbnailUpdate>.broadcast();

  /// Cached path to the thumbnail cache directory.
  String? _cacheDir;

  /// Whether the service has been disposed.
  bool _disposed = false;

  /// Stream that broadcasts when a thumbnail becomes available.
  Stream<ThumbnailUpdate> get updates => _updateController.stream;

  // ---------------------------------------------------------------------------
  // Initialization
  // ---------------------------------------------------------------------------

  /// Returns the cache directory path, creating it if needed.
  Future<String> _getCacheDir() async {
    if (_cacheDir != null) return _cacheDir!;
    final appDir = await getApplicationCacheDirectory();
    final thumbDir = Directory('${appDir.path}${Platform.pathSeparator}video_thumbnails');
    if (!thumbDir.existsSync()) {
      thumbDir.createSync(recursive: true);
    }
    _cacheDir = thumbDir.path;
    return _cacheDir!;
  }

  /// Generates a deterministic cache filename from a video file path.
  String _cacheKey(String videoPath) {
    final bytes = utf8.encode(videoPath.toLowerCase());
    final digest = sha1.convert(bytes);
    return '$digest.jpg';
  }

  // ---------------------------------------------------------------------------
  // Public API
  // ---------------------------------------------------------------------------

  /// Returns the cached thumbnail path for [videoPath], or generates one.
  ///
  /// Returns `null` if FFmpeg is unavailable or extraction fails.
  Future<String?> getThumbnail(String videoPath) async {
    if (_disposed) return null;

    // 1. Check in-memory cache
    final cached = _memoryCache[videoPath];
    if (cached != null) {
      if (File(cached).existsSync()) return cached;
      _memoryCache.remove(videoPath);
    }

    // 2. Check disk cache
    final cacheDir = await _getCacheDir();
    final cacheFile = File('$cacheDir${Platform.pathSeparator}${_cacheKey(videoPath)}');
    if (cacheFile.existsSync()) {
      // Validate: is the cache still fresh?
      try {
        final videoStat = File(videoPath).statSync();
        final cacheStat = cacheFile.statSync();
        if (cacheStat.modified.isAfter(videoStat.modified)) {
          _memoryCache[videoPath] = cacheFile.path;
          return cacheFile.path;
        }
        // Video was modified after cache — regenerate
      } catch (_) {
        // Video file might not exist anymore
        return null;
      }
    }

    // 3. Enqueue for generation
    return _enqueue(videoPath);
  }

  /// Request thumbnails for a batch of video paths. Does not wait for all to
  /// complete — results arrive via the [updates] stream.
  void preloadThumbnails(List<String> videoPaths) {
    for (final path in videoPaths) {
      getThumbnail(path); // Fire-and-forget; results come via stream
    }
  }

  /// Cancels all queued (not yet started) thumbnail generation jobs.
  void cancelPending() {
    for (final path in _queue) {
      final completers = _pending.remove(path);
      if (completers != null) {
        for (final c in completers) {
          c.complete(null);
        }
      }
    }
    _queue.clear();
  }

  /// Deletes all cached thumbnails from disk and clears the in-memory cache.
  Future<void> clearCache() async {
    _memoryCache.clear();
    cancelPending();
    try {
      final cacheDir = await _getCacheDir();
      final dir = Directory(cacheDir);
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
        dir.createSync(recursive: true);
      }
    } catch (_) {
      // Ignore errors during cache clearing
    }
  }

  /// Clean up resources.
  void dispose() {
    _disposed = true;
    cancelPending();
    _updateController.close();
  }

  // ---------------------------------------------------------------------------
  // Queue Management
  // ---------------------------------------------------------------------------

  Future<String?> _enqueue(String videoPath) {
    // If already pending, attach to the existing future
    if (_pending.containsKey(videoPath)) {
      final completer = Completer<String?>();
      _pending[videoPath]!.add(completer);
      return completer.future;
    }

    final completer = Completer<String?>();
    _pending[videoPath] = [completer];
    _queue.add(videoPath);
    _processNext();
    return completer.future;
  }

  void _processNext() {
    if (_disposed) return;
    while (_runningCount < _maxConcurrent && _queue.isNotEmpty) {
      final videoPath = _queue.removeAt(0);
      _runningCount++;
      _generateThumbnail(videoPath).then((thumbPath) {
        _runningCount--;
        final completers = _pending.remove(videoPath);
        if (completers != null) {
          for (final c in completers) {
            c.complete(thumbPath);
          }
        }
        if (thumbPath != null && !_disposed) {
          _updateController.add(
            ThumbnailUpdate(videoPath: videoPath, thumbnailPath: thumbPath),
          );
        }
        _processNext();
      });
    }
  }

  // ---------------------------------------------------------------------------
  // MediaKit-based Thumbnail & Metadata Generation
  // ---------------------------------------------------------------------------

  Future<String?> _generateThumbnail(String videoPath) async {
    if (_disposed) return null;

    final videoFile = File(videoPath);
    if (!videoFile.existsSync()) return null;

    Player? player;
    // Keep reference so garbage collection doesn't dispose it prematurely
    // during the async operations.
    // ignore: unused_local_variable
    VideoController? controller;
    // Declared here (not inside try) so the finally can always cancel it.
    StreamSubscription? sub;
    try {
      final cacheDir = await _getCacheDir();
      final outputPath = '$cacheDir${Platform.pathSeparator}${_cacheKey(videoPath)}';

      player = Player(
        configuration: const PlayerConfiguration(
          logLevel: MPVLogLevel.error,
        ),
      );
      controller = VideoController(player);

      final completer = Completer<void>();
      sub = player.stream.width.listen((width) {
        if (width != null && width > 0) {
          if (!completer.isCompleted) completer.complete();
          sub?.cancel();
        }
      });

      await player.open(Media(videoPath), play: false);

      // Wait for player to load (timeout after 3 seconds)
      await completer.future.timeout(const Duration(seconds: 3));

      // Determine seek position based on duration
      final duration = player.state.duration;
      Duration seekPos = const Duration(seconds: 10);
      if (duration.inSeconds > 0) {
        if (duration.inSeconds < 2) {
          seekPos = Duration.zero;
        } else if (duration.inSeconds < 10) {
          seekPos = Duration(seconds: (duration.inSeconds * 0.3).round());
        }
      }

      // Seek to the target frame
      if (seekPos > Duration.zero) {
        await player.seek(seekPos);
        // Wait a small delay to let the frame decode
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }

      // Take screenshot
      final bytes = await player.screenshot(format: 'image/jpeg');
      if (bytes != null && bytes.isNotEmpty) {
        final file = File(outputPath);
        await file.writeAsBytes(bytes);
        _memoryCache[videoPath] = outputPath;
        return outputPath;
      }
    } catch (_) {
      // Failed to generate thumbnail via media_kit
    } finally {
      // Cancel the width listener — on timeout it never fires (width stays
      // null), so without this the broadcast subscription leaks per probe.
      await sub?.cancel();
      // Always dispose player
      try {
        await player?.dispose();
      } catch (_) {}
    }

    return null;
  }

  /// Probes video metadata: duration string, duration in seconds, and resolution.
  /// Returns a map with keys: 'duration', 'durationSeconds', 'resolution'.
  Future<Map<String, dynamic>?> probeVideoMetadata(String videoPath) async {
    final videoFile = File(videoPath);
    if (!videoFile.existsSync()) return null;

    Player? player;
    // ignore: unused_local_variable
    VideoController? controller;
    // Declared here (not inside try) so the finally can always cancel it.
    StreamSubscription? sub;
    try {
      player = Player(
        configuration: const PlayerConfiguration(
          logLevel: MPVLogLevel.error,
        ),
      );
      controller = VideoController(player);

      final completer = Completer<void>();
      sub = player.stream.width.listen((width) {
        if (width != null && width > 0) {
          if (!completer.isCompleted) completer.complete();
          sub?.cancel();
        }
      });

      await player.open(Media(videoPath), play: false);

      // Wait for player to load (timeout after 3 seconds)
      await completer.future.timeout(const Duration(seconds: 3));

      final durationSec = player.state.duration.inMilliseconds / 1000.0;
      final width = player.state.width;
      final height = player.state.height;

      String? durationStr;
      int? durationSeconds;
      if (durationSec > 0) {
        durationSeconds = durationSec.round();
        final hours = durationSeconds ~/ 3600;
        final minutes = (durationSeconds % 3600) ~/ 60;
        final seconds = durationSeconds % 60;
        if (hours > 0) {
          durationStr =
              '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
        } else {
          durationStr =
              '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
        }
      }

      String? resolution;
      if (width != null && height != null && width > 0 && height > 0) {
        resolution = '$width×$height';
      }

      return {
        'duration': durationStr,
        'durationSeconds': durationSeconds,
        'resolution': resolution,
        'width': width,
        'height': height,
      };
    } catch (_) {
      // Failed to probe
    } finally {
      // Cancel the width listener so a timed-out probe doesn't leak it.
      await sub?.cancel();
      try {
        await player?.dispose();
      } catch (_) {}
    }
    return null;
  }
}
