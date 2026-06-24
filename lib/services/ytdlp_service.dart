import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Result from yt-dlp URL resolution.
/// YouTube DASH streams come as two separate URLs (video + audio).
class YtDlpResult {
  const YtDlpResult({required this.videoUrl, this.audioUrl});
  final String videoUrl;
  final String? audioUrl;
}

/// Lightweight metadata for a page URL: the human title, a thumbnail image
/// URL, and the duration. Used to enrich library cards and the player header
/// without downloading the media.
class YtDlpMetadata {
  const YtDlpMetadata({this.title, this.thumbnailUrl, this.durationSeconds});
  final String? title;
  final String? thumbnailUrl;
  final int? durationSeconds;

  /// Duration formatted as `h:mm:ss` / `m:ss`, or null when unknown.
  String? get durationLabel {
    final secs = durationSeconds;
    if (secs == null || secs <= 0) return null;
    final h = secs ~/ 3600;
    final m = (secs % 3600) ~/ 60;
    final s = secs % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
  }
}

/// Combined resolve + metadata from a single `yt-dlp -J` invocation: the
/// playable stream URL(s) AND the title / thumbnail / duration together, so the
/// single-video path can know the real title at play time with no second
/// process.
class YtDlpInfo {
  const YtDlpInfo({required this.result, required this.metadata});
  final YtDlpResult result;
  final YtDlpMetadata metadata;
}

/// Resolves YouTube / social-media page URLs to direct streamable media URLs
/// using a bundled yt-dlp binary.
class YtDlpService {
  static const _socialHosts = [
    'youtube.com',
    'youtu.be',
    'instagram.com',
    'facebook.com',
    'fb.watch',
    'vimeo.com',
    'dailymotion.com',
    'tiktok.com',
    'twitter.com',
    'x.com',
  ];

  // In-memory cache: same URL resolves instantly on re-play.
  // Loaded from DB on startup for fast access.
  static final Map<String, YtDlpResult> _cache = {};

  // Cache for manual quality picks, keyed by "url@@height". Kept separate from
  // the main resolve cache (and NOT persisted to DB) so a user choosing 480p
  // never overwrites the default best-quality entry for the same page URL.
  static final Map<String, YtDlpResult> _qualityCache = {};

  // In-flight deduplication for quality-specific resolves — same pattern as
  // _inflight for resolveUrl. Prevents duplicate yt-dlp processes when the user
  // switches quality rapidly.
  static final Map<String, Future<YtDlpResult>> _qualityInflight = {};

  /// Quality steps shown in the player's quality menu, as max video heights.
  /// 0 means "Auto" (best available up to 1080p — the default pipeline).
  static const List<int> qualitySteps = [0, 1080, 720, 480, 360, 240];

  /// Human label for a quality step height (0 → "Auto", 720 → "720p").
  static String qualityLabel(int height) => height <= 0 ? 'Auto' : '${height}p';

  /// yt-dlp format string constrained to a max video [height].
  ///
  /// Fallback chain is ordered from most-compatible to most-permissive.
  /// The final line uses `bestvideo+bestaudio` — never bare `best` — because
  /// bare `best` on YouTube can select a video-only DASH stream, leaving the
  /// player with no audio track at all.
  static String _formatForHeight(int height) {
    return 'bestvideo[ext=mp4][vcodec^=avc1][height<=$height]+bestaudio[ext=m4a]/'
        'bestvideo[vcodec^=avc1][height<=$height]+bestaudio[ext=m4a]/'
        'bestvideo[height<=$height]+bestaudio[ext=m4a]/'
        'bestvideo[height<=$height]+bestaudio/'
        'best[height<=$height]/'
        'bestvideo[ext=mp4][vcodec^=avc1]+bestaudio[ext=m4a]/'
        'bestvideo+bestaudio/best';
  }

  /// Resolves [url] constrained to a specific max video [height] (a manual
  /// quality pick). [height] <= 0 delegates to the default [resolveUrl]
  /// (Auto / best ≤ 1080p). Quality-specific results are cached in memory only.
  ///
  /// Concurrent requests for the same URL+height share one in-flight yt-dlp
  /// process rather than spawning duplicates (same dedup pattern as resolveUrl).
  static Future<YtDlpResult> resolveQuality(String url, int height,
      {int timeoutSeconds = 30}) {
    if (height <= 0) return resolveUrl(url, timeoutSeconds: timeoutSeconds);
    final key = '$url@@$height';
    final cached = _qualityCache[key];
    if (cached != null && _isFresh(cached)) return Future.value(cached);
    final pending = _qualityInflight[key];
    if (pending != null) return pending;
    final future = _runYtDlp(url, _formatForHeight(height), timeoutSeconds,
            persist: false)
        .then((r) {
      _qualityCache[key] = r;
      return r;
    });
    _qualityInflight[key] = future;
    return future.whenComplete(() => _qualityInflight.remove(key));
  }

  /// Warms the quality cache for [url] at 720p and 480p in the background
  /// (fire-and-forget). Called after a video starts playing so quality switches
  /// feel instant. Errors are swallowed — a failed pre-warm just means the
  /// switch resolves on demand.
  static void prewarmQualities(String url) {
    if (!needsResolving(url)) return;
    for (final h in [720, 480]) {
      final key = '$url@@$h';
      if (_qualityCache.containsKey(key) && _isFresh(_qualityCache[key]!)) continue;
      if (_qualityInflight.containsKey(key)) continue;
      resolveQuality(url, h).then((_) {}).catchError((_) {});
    }
  }

  // In-memory cache for fetched page metadata (title / thumbnail / duration).
  static final Map<String, YtDlpMetadata> _metaCache = {};

  // DB instance for persistent caching. Set by loadCaches() at startup.
  static dynamic _db;

  static String _ytDlpPath() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final bundled = '$exeDir\\yt-dlp.exe';
    if (File(bundled).existsSync()) return bundled;
    return 'yt-dlp';
  }

  static bool needsResolving(String url) {
    final lower = url.toLowerCase();
    return _socialHosts.any((h) => lower.contains(h));
  }

  /// Warms the resolve cache for [url] in the background (fire-and-forget), so a
  /// later [resolveUrl] returns instantly. Used to pre-resolve the next/previous
  /// playlist items while the current one plays. Errors are swallowed — a failed
  /// prefetch just means the real resolve happens on demand later.
  static void prefetch(String url) {
    if (!needsResolving(url)) return;
    // Re-warm if there's no entry OR the cached one has gone stale — otherwise a
    // dead neighbor URL is "cached" yet useless, and the switch pays a full
    // resolve anyway. Mirrors resolveUrl's freshness check.
    final cached = _cache[url];
    if (cached != null && _isFresh(cached)) return;
    resolveUrl(url).then((_) {}).catchError((_) {});
  }

  /// The earliest signed-expiry embedded in a resolved result's URL(s).
  /// googlevideo (and most CDNs) sign every stream URL with an
  /// `expire=<unix-seconds>` param (sometimes `/expire/<secs>/` in the path),
  /// after which the URL returns HTTP 403. Returns the soonest expiry across the
  /// video + audio URLs, or null when none is found (unknown CDN).
  static DateTime? _streamExpiry(YtDlpResult r) {
    final re = RegExp(r'expire[=/](\d+)');
    DateTime? earliest;
    for (final u in [r.videoUrl, r.audioUrl]) {
      if (u == null || u.isEmpty) continue;
      final m = re.firstMatch(u);
      if (m == null) continue;
      final secs = int.tryParse(m.group(1)!);
      if (secs == null) continue;
      final dt = DateTime.fromMillisecondsSinceEpoch(secs * 1000);
      if (earliest == null || dt.isBefore(earliest)) earliest = dt;
    }
    return earliest;
  }

  /// True when [r]'s signed URL(s) still have comfortable life left (5-minute
  /// safety margin), or carry no detectable expiry. Guards cache reads so a
  /// long-lived in-memory entry is never handed to mpv after it has died — the
  /// "video won't play" bug where a day-old googlevideo URL 403s on replay.
  static bool _isFresh(YtDlpResult r) {
    final exp = _streamExpiry(r);
    if (exp == null) return true; // unknown CDN expiry — assume usable
    return DateTime.now().isBefore(exp.subtract(const Duration(minutes: 5)));
  }

  /// Runs yt-dlp to extract the best direct stream URL(s) for [url].
  /// Returns a [YtDlpResult] with a video URL and — when YouTube uses DASH
  /// separate streams — an audio URL too.
  ///
  /// Throws [YtDlpException] on failure. Implements retry logic with exponential
  /// backoff and multiple format fallbacks for robustness.
  // De-dupes concurrent resolves of the same URL: a play tap shares a prefetch
  // already in flight instead of spawning a second ~8s yt-dlp for the same URL.
  static final Map<String, Future<YtDlpResult>> _inflight = {};

  static Future<YtDlpResult> resolveUrl(String url,
      {int maxRetries = 2, int timeoutSeconds = 30}) {
    final cached = _cache[url];
    if (cached != null) {
      // A cached signed URL is only useful while it's still valid; serving a
      // dead one is exactly why playback fails on a replay. Re-resolve instead.
      if (_isFresh(cached)) return Future.value(cached);
      _cache.remove(url);
    }
    // Join an in-flight resolve (e.g. a prefetch already warming this URL)
    // instead of launching a duplicate process — the tap waits only the
    // remainder of the resolve the prefetch started.
    final pending = _inflight[url];
    if (pending != null) return pending;
    final future = _resolveUrlUncached(url,
        maxRetries: maxRetries, timeoutSeconds: timeoutSeconds);
    _inflight[url] = future;
    return future.whenComplete(() => _inflight.remove(url));
  }

  /// Runs the actual yt-dlp resolve (retry + format fallback). Callers go
  /// through [resolveUrl], which adds caching and in-flight de-duplication.
  static Future<YtDlpResult> _resolveUrlUncached(String url,
      {int maxRetries = 2, int timeoutSeconds = 30}) async {
    // Format strings in fallback order: aggressive → conservative → anything
    const formats = [
      // Prefer H.264 + m4a: most compatible, fastest resolve
      'bestvideo[ext=mp4][vcodec^=avc1][height<=1080]+bestaudio[ext=m4a]/best[ext=mp4][vcodec^=avc1]/best[ext=mp4]',
      // Fallback: VP9 if H.264 unavailable
      'bestvideo[vcodec^=vp9][height<=1080]+bestaudio/best[vcodec^=vp9]',
      // Final fallback: any format that plays
      'best[ext=mp4]/best',
    ];

    for (var formatIdx = 0; formatIdx < formats.length; formatIdx++) {
      for (var attempt = 0; attempt <= maxRetries; attempt++) {
        try {
          final result = await _runYtDlp(
            url,
            formats[formatIdx],
            timeoutSeconds,
          );
          _cache[url] = result;
          return result;
        } on TimeoutException {
          // Timeout: retry with backoff
          if (attempt < maxRetries) {
            await Future.delayed(Duration(seconds: 1 << attempt)); // 1s, 2s, 4s
            continue;
          }
          // Last format, last retry: throw
          if (formatIdx == formats.length - 1) {
            throw YtDlpException(
                'Video resolve timed out (30s). Check your network and try again.');
          }
          // Try next format
          break;
        } on YtDlpException {
          // Format not available: try next format
          if (formatIdx == formats.length - 1) rethrow;
          break;
        } catch (e) {
          if (attempt < maxRetries) {
            await Future.delayed(Duration(seconds: 1 << attempt));
            continue;
          }
          if (formatIdx == formats.length - 1) rethrow;
          break;
        }
      }
    }

    throw YtDlpException('Could not resolve video. All formats failed.');
  }

  /// Internal: runs yt-dlp with a specific format string and timeout.
  static Future<YtDlpResult> _runYtDlp(
    String url,
    String format,
    int timeoutSeconds, {
    bool persist = true,
  }) async {
    final ytdlp = _ytDlpPath();
    try {
      final result = await Process.run(
        ytdlp,
        [
          '--format', format,
          '--get-url',
          '--no-playlist',
          '--no-warnings',
          '--no-check-formats',
          '--extractor-retries', '1',
          '--socket-timeout', '20',
          '--http-chunk-size', '10M',
          url,
        ],
        runInShell: false,
        // yt-dlp emits UTF-8; decode leniently so non-ASCII/emoji output never
        // throws a FormatException and is decoded correctly.
        stdoutEncoding: const Utf8Codec(allowMalformed: true),
        stderrEncoding: const Utf8Codec(allowMalformed: true),
      ).timeout(Duration(seconds: timeoutSeconds));

      if (result.exitCode != 0) {
        final err = (result.stderr as String).trim();
        if (err.contains('ERROR: ')) {
          throw YtDlpException(err.split('ERROR: ').last.split('\n').first);
        }
        throw YtDlpException(
            err.isNotEmpty ? err : 'yt-dlp failed (code ${result.exitCode})');
      }

      final lines = (result.stdout as String)
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty && l.startsWith('http'))
          .toList();

      if (lines.isEmpty) {
        throw YtDlpException('No playable URL found for this format.');
      }

      // Two URLs = DASH: first is video-only, second is audio-only.
      final ytdlpResult = lines.length >= 2
          ? YtDlpResult(videoUrl: lines[0], audioUrl: lines[1])
          : YtDlpResult(videoUrl: lines[0]);
      // Save to DB for next time (fire-and-forget). Skipped for quality-specific
      // resolves so they never overwrite the default best-quality cache entry.
      if (persist) _saveToDB(url, ytdlpResult).catchError((_) {});
      return ytdlpResult;
    } on TimeoutException {
      rethrow;
    }
  }

  /// Extracts the 11-char YouTube video id from a watch / youtu.be / shorts /
  /// embed URL, or null when [url] isn't a single YouTube video link.
  static String? youtubeVideoId(String url) {
    final uri = Uri.tryParse(url.startsWith('http') ? url : 'https://$url');
    if (uri == null) return null;
    final host = uri.host.replaceFirst('www.', '').replaceFirst('m.', '');
    if (host == 'youtu.be') {
      return uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null;
    }
    if (host == 'youtube.com') {
      final v = uri.queryParameters['v'];
      if (v != null && v.isNotEmpty) return v;
      if (uri.pathSegments.length >= 2 &&
          (uri.pathSegments.first == 'shorts' ||
              uri.pathSegments.first == 'embed')) {
        return uri.pathSegments[1];
      }
    }
    return null;
  }

  /// Returns a human-readable reason if [url] points at YouTube content we
  /// cannot play (a channel, @handle, user/creator profile, search results,
  /// or a feed page), or `null` when the URL is a playable kind (video, short,
  /// playlist, live stream) or a non-YouTube URL.
  ///
  /// This is the single pre-scan gate used to block unsupported content BEFORE
  /// metadata/stream extraction or player init (Task 6). It reuses the same
  /// parsing as [youtubeVideoId] / [isPlaylistUrl] rather than duplicating logic.
  static String? unsupportedReason(String url) {
    final uri = Uri.tryParse(url.startsWith('http') ? url : 'https://$url');
    if (uri == null) return null;
    final host = uri.host.replaceFirst('www.', '').replaceFirst('m.', '');
    final isYouTube = host == 'youtube.com' || host == 'youtu.be';
    if (!isYouTube) return null; // non-YouTube → let the normal pipeline decide

    // youtu.be/<id> short links are always a single video.
    if (host == 'youtu.be') return null;

    final segments = uri.pathSegments;
    final query = uri.queryParameters;

    // A single video, a short, an embed, a YouTube /live/<id>, or any URL that
    // carries a playlist (list=) is supported.
    final hasVideoId = (query['v']?.isNotEmpty ?? false) ||
        (segments.length >= 2 &&
            (segments.first == 'shorts' ||
                segments.first == 'embed' ||
                segments.first == 'live'));
    final hasPlaylist = query['list']?.isNotEmpty ?? false;
    if (hasVideoId || hasPlaylist) return null;

    // Channels / @handles / user & creator pages / search / feeds are not a
    // single playable item.
    if (segments.isEmpty) {
      return 'This looks like the YouTube home page, not a video. '
          'Paste a link to a specific video, short, playlist, or live stream.';
    }
    final first = segments.first.toLowerCase();
    if (first.startsWith('@') ||
        first == 'channel' ||
        first == 'c' ||
        first == 'user' ||
        first == 'results' ||
        first == 'feed' ||
        first == 'hashtag' ||
        first == 'gaming' ||
        first == 'playlists') {
      return 'Channels, @handles, and profile pages aren’t supported. '
          'Open a specific video, short, playlist, or live stream instead.';
    }

    // Unknown YouTube path shape with no video id and no playlist — block it
    // rather than letting it reach the player.
    return 'This YouTube link isn’t a playable video, short, playlist, or live '
        'stream. Please paste a direct video link.';
  }

  /// A guaranteed thumbnail for a YouTube [url], derived from the video id
  /// (`hqdefault.jpg` exists for every public video), or null for non-YouTube
  /// URLs. Lets cards show artwork instantly without waiting on yt-dlp.
  static String? deriveYoutubeThumb(String url) {
    final id = youtubeVideoId(url);
    return id != null ? 'https://i.ytimg.com/vi/$id/hqdefault.jpg' : null;
  }

  /// Normalizes a YouTube URL to a standard format for yt-dlp processing.
  /// Ensures the URL has a protocol, removes tracking parameters, and cleans up common issues.
  static String _normalizeUrl(String url) {
    var normalized = url.trim();

    // Add https:// if no protocol
    if (!normalized.startsWith('http://') && !normalized.startsWith('https://')) {
      normalized = 'https://$normalized';
    }

    // Parse and clean up the URL
    final uri = Uri.tryParse(normalized);
    if (uri == null) return normalized;

    // Reconstruct without tracking parameters like &t= (timestamp) for cleaner processing
    final params = Map<String, String>.from(uri.queryParameters);
    // Remove parameters that can confuse yt-dlp metadata extraction
    params.removeWhere((key, _) =>
      key.toLowerCase() == 'feature' ||
      key.toLowerCase() == 'app' ||
      key.toLowerCase() == 'si'  // YouTube shares often add this
    );

    final cleanUri = uri.replace(queryParameters: params);
    return cleanUri.toString();
  }

  /// Fetches the title, thumbnail URL, and duration for [url] without
  /// downloading the media. Returns an empty [YtDlpMetadata] (all-null fields)
  /// rather than throwing, so callers can fall back to a URL-derived name.
  ///
  /// Uses streaming line-by-line processing (like playlist fetching) for better
  /// timeout handling. Implements retry logic with exponential backoff.
  static Future<YtDlpMetadata> fetchMetadata(String url,
      {int maxRetries = 3, int timeoutSeconds = 30}) async {
    if (_metaCache.containsKey(url)) return _metaCache[url]!;

    final normalizedUrl = _normalizeUrl(url);
    // Guaranteed YouTube thumbnail from the video id — shown even if the title
    // fetch is slow or fails, so the card is never image-less. Null for non-YT.
    final derivedThumb = deriveYoutubeThumb(url);
    // All failure paths return at least the derived thumbnail (never cached, so
    // the title is retried next time).
    final fallbackMeta = YtDlpMetadata(thumbnailUrl: derivedThumb);

    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      Process? process;
      try {
        // yt-dlp emits exactly one line per --print (in order: title, thumbnail,
        // duration), printing "NA" for unknown fields. Collect positionally —
        // do NOT skip blank/NA lines or the remaining fields shift out of place.
        final fields = <String>[];
        final startTime = DateTime.now();

        process = await Process.start(
          _ytDlpPath(),
          [
            '--no-playlist',
            '--no-warnings',
            '--skip-download',
            '--print', '%(title)s',
            '--print', '%(thumbnail)s',
            '--print', '%(duration)s',
            '--extractor-retries', '3',
            '--socket-timeout', '20',
            normalizedUrl,
          ],
          runInShell: false,
        );

        // Stream stdout line by line; the timeout fires if no line arrives
        // within [timeoutSeconds] (yt-dlp emits everything once extraction ends).
        // On timeout we rethrow so the catch below can kill the orphaned process
        // before the next retry — otherwise stale yt-dlp processes pile up and
        // starve the next attempt (the contention this whole fix is about).
        await process.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .timeout(Duration(seconds: timeoutSeconds))
            .forEach((line) => fields.add(line.trim()));

        final exitCode = await process.exitCode;

        // Maps a positional field to null when missing/empty/NA.
        String? field(int i) {
          if (i >= fields.length) return null;
          final v = fields[i];
          return (v.isEmpty || v == 'NA') ? null : v;
        }

        if (exitCode == 0) {
          final elapsed = DateTime.now().difference(startTime).inSeconds;
          final meta = YtDlpMetadata(
            title: field(0),
            thumbnailUrl: field(1) ?? derivedThumb,
            durationSeconds: int.tryParse((field(2) ?? '').split('.').first),
          );
          debugPrint('[YtDlpService] fetchMetadata ok in ${elapsed}s: title=${meta.title}');
          // Only cache a genuinely useful result, so a transient title-less
          // success doesn't get pinned in the cache and block later retries.
          if (meta.title != null || meta.thumbnailUrl != null) {
            _metaCache[url] = meta;
            _saveMetaToDB(url, meta).catchError((_) {});
          }
          return meta;
        }

        final stderr = await process.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .join();
        debugPrint('[YtDlpService] fetchMetadata exit $exitCode (attempt $attempt): ${stderr.trim()}');
        if (attempt < maxRetries) {
          await Future.delayed(Duration(seconds: 1 << attempt)); // 1s, 2s, 4s, 8s
          continue;
        }
        return fallbackMeta;
      } on TimeoutException catch (e) {
        process?.kill(); // don't leave a stalled yt-dlp running into the retry
        debugPrint('[YtDlpService] fetchMetadata timeout on attempt $attempt: $e');
        if (attempt < maxRetries) {
          await Future.delayed(Duration(seconds: 1 << attempt));
          continue;
        }
        return fallbackMeta;
      } catch (e) {
        process?.kill();
        debugPrint('[YtDlpService] fetchMetadata error on attempt $attempt: $e');
        if (attempt < maxRetries) {
          await Future.delayed(Duration(seconds: 1 << attempt));
          continue;
        }
        return fallbackMeta;
      }
    }
    return fallbackMeta;
  }

  /// One-shot extraction for a single video [url]: runs `yt-dlp -J` ONCE and
  /// parses the JSON for BOTH the playable stream URL(s) and the title /
  /// thumbnail / duration. Mirrors [resolveUrl]'s format preference (H.264+m4a,
  /// then VP9, DASH video+audio split) and primes the resolve + metadata caches
  /// so a later [resolveUrl]/[fetchMetadata] returns instantly with no new
  /// process. Returns null on failure so the caller can fall back to the
  /// derived thumbnail + URL-derived name.
  static Future<YtDlpInfo?> fetchInfo(String url,
      {int timeoutSeconds = 30}) async {
    final normalizedUrl = _normalizeUrl(url);
    final derivedThumb = deriveYoutubeThumb(url);
    Process? process;
    try {
      process = await Process.start(
        _ytDlpPath(),
        [
          // Same format preference order as resolveUrl.
          '--format',
          'bestvideo[ext=mp4][vcodec^=avc1][height<=1080]+bestaudio[ext=m4a]/'
              'best[ext=mp4][vcodec^=avc1]/best[ext=mp4]/'
              'bestvideo[vcodec^=vp9][height<=1080]+bestaudio/best',
          '--dump-single-json',
          '--no-playlist',
          '--no-warnings',
          '--no-check-formats',
          '--extractor-retries', '3',
          '--socket-timeout', '20',
          normalizedUrl,
        ],
        runInShell: false,
      );

      // Attach both listeners before awaiting so neither pipe can fill and
      // deadlock while we read the other.
      final stdoutFuture = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final stderrFuture = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final out = await stdoutFuture.timeout(Duration(seconds: timeoutSeconds));
      final exitCode = await process.exitCode;
      if (exitCode != 0) {
        debugPrint('[YtDlpService] fetchInfo exit $exitCode: ${(await stderrFuture).trim()}');
        return null;
      }

      final root = jsonDecode(out) as Map<String, dynamic>;
      String? str(Object? v) {
        if (v == null) return null;
        final s = v.toString().trim();
        return (s.isEmpty || s == 'NA' || s == 'null') ? null : s;
      }

      // ---- Metadata ----
      final d = root['duration'];
      final meta = YtDlpMetadata(
        title: str(root['title']),
        thumbnailUrl: str(root['thumbnail']) ?? derivedThumb,
        durationSeconds: d is num ? d.toInt() : int.tryParse(str(d) ?? ''),
      );

      // ---- Stream URL(s) ---- yt-dlp exposes the chosen format(s) for the
      // selector in `requested_formats` (DASH: video-only + audio-only) or, for
      // a pre-muxed best, the top-level `url`.
      String? videoUrl, audioUrl;
      final reqFormats = root['requested_formats'];
      if (reqFormats is List && reqFormats.isNotEmpty) {
        for (final f in reqFormats.whereType<Map>()) {
          final fUrl = str(f['url']);
          if (fUrl == null) continue;
          final acodec = (f['acodec'] ?? '').toString();
          final vcodec = (f['vcodec'] ?? '').toString();
          if (vcodec != 'none' && (acodec == 'none' || acodec.isEmpty)) {
            videoUrl ??= fUrl; // video-only (DASH)
          } else if (acodec != 'none' && vcodec == 'none') {
            audioUrl ??= fUrl; // audio-only (DASH)
          } else {
            videoUrl ??= fUrl; // muxed
          }
        }
      }
      videoUrl ??= str(root['url']); // pre-muxed single stream

      // Always cache metadata so the title/thumbnail stick even if no URL came
      // back (resolveUrl can re-resolve on demand for playback).
      if (meta.title != null || meta.thumbnailUrl != null) {
        _metaCache[url] = meta;
        _saveMetaToDB(url, meta).catchError((_) {});
      }
      if (videoUrl == null) {
        debugPrint('[YtDlpService] fetchInfo: no playable URL in JSON (metadata only)');
        return YtDlpInfo(
          result: const YtDlpResult(videoUrl: ''),
          metadata: meta,
        );
      }

      final result = YtDlpResult(videoUrl: videoUrl, audioUrl: audioUrl);
      // Prime the resolve cache so playback / next play needs no extra process.
      _cache[url] = result;
      _saveToDB(url, result).catchError((_) {});
      debugPrint('[YtDlpService] fetchInfo ok: title=${meta.title} '
          'thumb=${meta.thumbnailUrl != null} dur=${meta.durationSeconds} '
          'dash=${audioUrl != null}');
      return YtDlpInfo(result: result, metadata: meta);
    } on TimeoutException {
      process?.kill();
      debugPrint('[YtDlpService] fetchInfo timeout');
      return null;
    } catch (e) {
      process?.kill();
      debugPrint('[YtDlpService] fetchInfo error: $e');
      return null;
    }
  }

  /// Clears the resolved-URL cache (e.g. when URLs expire).
  static void clearCache() {
    _cache.clear();
    _metaCache.clear();
    _qualityCache.clear();
  }

  /// Returns cache statistics for debugging/monitoring.
  static Map<String, int> getCacheStats() {
    return {
      'resolveCache': _cache.length,
      'metadataCache': _metaCache.length,
    };
  }

  /// Clears only the metadata cache (for settings/control).
  static void clearMetadataCache() => _metaCache.clear();

  /// Clears only the resolve cache.
  static void clearResolveCache() => _cache.clear();

  /// Drops the cached resolve for [url] from BOTH memory and the DB, so the next
  /// [resolveUrl] re-runs yt-dlp instead of re-serving a URL that turned out to
  /// be dead. The `expire=` TTL catches the common case, but YouTube can revoke
  /// a still-"unexpired" URL (IP/session binding); the only proof a cached URL
  /// is bad is a real playback failure, so the player calls this on mpv error /
  /// failed-to-start and then re-resolves — making the cache self-healing.
  static Future<void> invalidate(String url) async {
    _cache.remove(url);
    // Drop any quality-specific variants of this URL too — they share the same
    // signed CDN tokens and die together.
    _qualityCache.removeWhere((k, _) => k.startsWith('$url@@'));
    if (_db == null) return;
    try {
      await _db!.delete('url_cache', where: 'url = ?', whereArgs: [url]);
    } catch (e) {
      debugPrint('[YtDlpService] invalidate failed: $e');
    }
  }

  /// Initializes DB persistence. Call once at app startup.
  static Future<void> initDatabase(dynamic database) async {
    _db = database;
    await loadCachesFromDb();
  }

  /// Loads all non-expired caches from DB into memory (fast access).
  /// Called on app startup. Stale entries (past expiry) are deleted.
  static Future<void> loadCachesFromDb() async {
    if (_db == null) return;
    try {
      final now = DateTime.now().toIso8601String();

      // Load URL cache
      final urlRows = await _db!.query(
        'url_cache',
        where: 'expires_at IS NULL OR expires_at > ?',
        whereArgs: [now],
      );
      for (final row in urlRows) {
        final url = row['url'] as String;
        _cache[url] = YtDlpResult(
          videoUrl: row['video_url'] as String,
          audioUrl: row['audio_url'] as String?,
        );
      }

      // Load metadata cache
      final metaRows = await _db!.query(
        'metadata_cache',
        where: 'expires_at IS NULL OR expires_at > ?',
        whereArgs: [now],
      );
      for (final row in metaRows) {
        final url = row['url'] as String;
        _metaCache[url] = YtDlpMetadata(
          title: row['title'] as String?,
          thumbnailUrl: row['thumbnail_url'] as String?,
          durationSeconds: row['duration_seconds'] as int?,
        );
      }

      // Delete expired entries and enforce max 500-item limit (LRU)
      await _pruneOldCaches();
    } catch (_) {
      // DB not ready or corrupted — continue with empty caches
    }
  }

  /// Saves resolved URL to DB cache (7-day TTL).
  ///
  /// Uses a raw `INSERT OR REPLACE` rather than `insert(conflictAlgorithm: …)`:
  /// `_db` is typed `dynamic`, so passing the sqflite `ConflictAlgorithm` enum
  /// here would require coupling this file to sqflite. The raw SQL keeps the
  /// service decoupled and sidesteps an earlier bug where a bare int was passed
  /// for `conflictAlgorithm` and every write threw (silently caught).
  static Future<void> _saveToDB(String url, YtDlpResult result) async {
    if (_db == null) return;
    try {
      // Expire the row when the signed stream URL itself expires (googlevideo
      // `expire=`, ~6h) minus a safety margin — NOT on a fixed 7-day clock,
      // which made the cache outlive the URLs and serve dead links for days.
      // Fall back to a short TTL when no embedded expiry is present.
      final expiry = _streamExpiry(result)?.subtract(const Duration(minutes: 5)) ??
          DateTime.now().add(const Duration(hours: 5));
      final expiresAt = expiry.toIso8601String();
      await _db!.rawInsert(
        'INSERT OR REPLACE INTO url_cache (url, video_url, audio_url, expires_at) '
        'VALUES (?, ?, ?, ?)',
        [url, result.videoUrl, result.audioUrl, expiresAt],
      );
      await _pruneOldCaches();
    } catch (e) {
      debugPrint('[YtDlpService] _saveToDB failed: $e');
    }
  }

  /// Saves metadata to DB cache (7-day TTL). See [_saveToDB] for why this uses
  /// raw `INSERT OR REPLACE` instead of `insert(conflictAlgorithm: …)`.
  static Future<void> _saveMetaToDB(String url, YtDlpMetadata meta) async {
    if (_db == null) return;
    try {
      final expiresAt =
          DateTime.now().add(Duration(days: 7)).toIso8601String();
      await _db!.rawInsert(
        'INSERT OR REPLACE INTO metadata_cache '
        '(url, title, thumbnail_url, duration_seconds, expires_at) '
        'VALUES (?, ?, ?, ?, ?)',
        [url, meta.title, meta.thumbnailUrl, meta.durationSeconds, expiresAt],
      );
    } catch (e) {
      debugPrint('[YtDlpService] _saveMetaToDB failed: $e');
    }
  }

  /// Prunes expired and excess cache entries (keeps max 500 items, LRU).
  static Future<void> _pruneOldCaches() async {
    if (_db == null) return;
    try {
      final now = DateTime.now().toIso8601String();

      // Delete expired
      await _db!
          .delete('url_cache', where: 'expires_at IS NOT NULL AND expires_at <= ?', whereArgs: [now]);
      await _db!.delete('metadata_cache',
          where: 'expires_at IS NOT NULL AND expires_at <= ?', whereArgs: [now]);

      // Enforce max 500 items (LRU: delete oldest)
      final urlCountRow = await _db!.rawQuery('SELECT COUNT(*) as cnt FROM url_cache');
      final urlCount = (urlCountRow.isNotEmpty ? (urlCountRow.first['cnt'] as int?) : 0) ?? 0;
      if (urlCount > 500) {
        final excess = urlCount - 500;
        await _db!.delete('url_cache',
            where: 'id IN (SELECT id FROM url_cache ORDER BY cached_at ASC LIMIT ?)',
            whereArgs: [excess]);
      }

      final metaCountRow = await _db!.rawQuery('SELECT COUNT(*) as cnt FROM metadata_cache');
      final metaCount = (metaCountRow.isNotEmpty ? (metaCountRow.first['cnt'] as int?) : 0) ?? 0;
      if (metaCount > 500) {
        final excess = metaCount - 500;
        await _db!.delete('metadata_cache',
            where: 'id IN (SELECT id FROM metadata_cache ORDER BY cached_at ASC LIMIT ?)',
            whereArgs: [excess]);
      }
    } catch (_) {}
  }

  /// Clears all DB caches (keeps in-memory until app restart).
  static Future<void> clearDatabaseCaches() async {
    if (_db == null) return;
    try {
      await _db!.delete('url_cache');
      await _db!.delete('metadata_cache');
    } catch (_) {}
  }

  /// Returns cache age for a URL (null if not cached or expired).
  static Future<String?> getCacheAge(String url) async {
    if (_db == null) return null;
    try {
      final row = await _db!.query(
        'url_cache',
        where: 'url = ? AND (expires_at IS NULL OR expires_at > ?)',
        whereArgs: [url, DateTime.now().toIso8601String()],
        limit: 1,
      );
      if (row.isEmpty) return null;
      final cachedAt = DateTime.parse(row.first['cached_at'] as String);
      final age = DateTime.now().difference(cachedAt);
      if (age.inSeconds < 60) return 'now';
      if (age.inMinutes < 60) return '${age.inMinutes}m ago';
      if (age.inHours < 24) return '${age.inHours}h ago';
      return '${age.inDays}d ago';
    } catch (_) {
      return null;
    }
  }
}

class YtDlpException implements Exception {
  const YtDlpException(this.message);
  final String message;

  @override
  String toString() => 'YtDlpException: $message';
}
