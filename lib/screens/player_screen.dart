import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../models/db_models.dart' show PlaybackPrefsRow;
import '../models/playback_settings.dart';
import '../repositories/library_store.dart';
import '../services/opensubtitles_service.dart';
import '../services/ytdlp_service.dart';
import 'playlists_screen.dart' show showAddToPlaylistDialog;
import 'screen_shared.dart';
import 'screen_widgets.dart';

/// Playback-speed steps offered in the menu — identical to YouTube's set.
const List<double> kSpeedSteps = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

/// Maximum volume percentage — VLC-style boost allows amplification up to 200%.
const double kMaxVolume = 200.0;

/// Aspect-ratio presets, VLC-style. The value is the mpv
/// `video-aspect-override` string; 'Default' uses the source ratio ('-1').
const Map<String, String> kAspectRatios = {
  'Default': '-1',
  '16:9': '16:9',
  '4:3': '4:3',
  '1:1': '1:1',
  '16:10': '16:10',
  '2.35:1': '2.35:1',
  '2.39:1': '2.39:1',
  '5:4': '5:4',
};

/// Zoom presets, VLC-style. Multiplier applied to the video; mpv `video-zoom`
/// is logarithmic (log2 of the factor).
const List<double> kZoomLevels = [1.0, 1.25, 1.5, 2.0, 3.0, 4.0];

/// Formats a [Duration] as a clock string: `1:02:03` (h:mm:ss) or `2:03` (m:ss).
String formatClock(Duration d) {
  final hours = d.inHours;
  final minutes = d.inMinutes.remainder(60);
  final seconds = d.inSeconds.remainder(60);
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

String zoomLabel(double z) =>
    '${z.toString().replaceFirst(RegExp(r'\.0$'), '')}x';

/// A playback failure translated for humans: a short [title], an actionable
/// [hint], and the raw technical [detail] — kept because users report bugs
/// with it, but rendered smaller in the overlay so it never shouts.
class FriendlyError {
  const FriendlyError(this.title, this.hint, [this.detail]);
  final String title;
  final String hint;
  final String? detail;

  /// Composed for the `_loadError` convention the overlay renders: line 1 is
  /// the title, following lines the hint, and a blank line separates the
  /// technical-detail block that draws in the smallest tier.
  String get overlayText =>
      detail == null ? '$title\n$hint' : '$title\n$hint\n\n$detail';
}

/// Maps a raw yt-dlp / mpv / Dart error string to plain language. Match order
/// matters: site-policy messages (private, age, region…) are checked before
/// generic HTTP / network patterns because yt-dlp often includes both (e.g. a
/// private video also surfaces as a 403).
FriendlyError friendlyPlaybackError(String raw) {
  final trimmed = raw.trim();
  // Raw yt-dlp stderr can run long — clamp so the overlay stays readable.
  final detail =
      trimmed.length > 200 ? '${trimmed.substring(0, 200)}…' : trimmed;
  final lower = trimmed.toLowerCase();

  // --- Site-policy failures (most specific text first) ---
  if (lower.contains('sign in to confirm your age') ||
      lower.contains('age-restricted') ||
      lower.contains('age restricted')) {
    return FriendlyError(
        'This video is age-restricted.',
        'Age-restricted videos need a signed-in account and can’t be played here.',
        detail);
  }
  if (lower.contains('private video')) {
    return FriendlyError('This video is private.',
        'Only people the uploader allows can watch it.', detail);
  }
  if (lower.contains('members-only') || lower.contains('join this channel')) {
    return FriendlyError('This video is for channel members only.',
        'It needs a paid channel membership to watch.', detail);
  }
  if (lower.contains('not available in your country') ||
      lower.contains('geo restricted') ||
      lower.contains('geo-restricted')) {
    return FriendlyError('This video isn’t available in your region.',
        'The uploader or platform has blocked it here.', detail);
  }
  if (lower.contains('video unavailable') ||
      lower.contains('has been removed') ||
      lower.contains('no longer available') ||
      lower.contains('account associated with this video has been terminated')) {
    return FriendlyError('This video is no longer available.',
        'It may have been deleted or taken down. Try another video.', detail);
  }

  // --- HTTP-level failures (word-boundary regex: a bare contains('403')
  // would false-match digits inside stream URLs echoed in the error) ---
  if (RegExp(r'\b403\b').hasMatch(lower) || lower.contains('forbidden')) {
    return FriendlyError('The stream link was blocked or has expired.',
        'Retry — a fresh link usually fixes this.', detail);
  }
  if (RegExp(r'\b404\b').hasMatch(lower) || lower.contains('not found')) {
    return FriendlyError('The video could not be found.',
        'The link may be wrong, or the video was removed.', detail);
  }
  if (RegExp(r'\b429\b').hasMatch(lower) ||
      lower.contains('too many requests')) {
    return FriendlyError('The site is limiting requests right now.',
        'Wait a minute, then retry.', detail);
  }

  // --- Network / transport failures (DNS before timeout: a DNS failure
  // message can also mention a timeout) ---
  if (lower.contains('getaddrinfo') ||
      lower.contains('failed to resolve') ||
      lower.contains('unable to download webpage') ||
      lower.contains('network is unreachable') ||
      lower.contains('no address associated')) {
    return FriendlyError('No internet connection.',
        'Check your network, then retry.', detail);
  }
  if (lower.contains('timed out') || lower.contains('timeout')) {
    return FriendlyError('The connection timed out.',
        'The network or the site is slow right now — retry in a moment.',
        detail);
  }

  // --- Player / format failures ---
  if (lower.contains('unsupported url')) {
    return FriendlyError('This link isn’t supported.',
        'Paste a direct link to a video, short, or playlist.', detail);
  }
  if (lower.contains('no decoder') || lower.contains('unsupported codec')) {
    return FriendlyError('This video format isn’t supported.',
        'The codec can’t be decoded on this device.', detail);
  }
  if (lower.contains('hls')) {
    return FriendlyError('The stream had a problem.',
        'Live/HLS streams can drop out — retry to reconnect.', detail);
  }

  // Nothing matched — stay friendly, keep the raw text (smaller) because
  // user debugging matters.
  return FriendlyError('Couldn’t play this video.',
      'Retry usually fixes temporary stream problems.', detail);
}

/// Compact chip label: 1.0 → "1x", 1.5 → "1.5x", 2.0 → "2x".
String speedLabelShort(double s) =>
    '${s.toString().replaceFirst(RegExp(r'\.0$'), '')}x';

/// Menu label: 1.0 → "Normal" (like YouTube), others → "1.5x".
String speedLabelMenu(double s) => s == 1.0 ? 'Normal' : speedLabelShort(s);

/// Full desktop video player interface with controls and video information.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.onNavigate,
    required this.player,
    required this.videoController,
    this.video,
    this.isFavorite = false,
    this.isWatchLater = false,
    this.resumeFromSeconds,
    this.playbackPrefs,
    this.playbackSettings,
    this.onPlaybackSettingsChanged,
    this.onProgress,
    this.onToggleFavorite,
    this.onToggleWatchLater,
    this.onPiPToggle,
    this.onExitPlayer,
    this.onNext,
    this.onPrevious,
    this.playlistTitle,
    this.playlistVideos,
    this.currentPlaylistIndex,
    this.playlistLoading = false,
    this.onPlaylistVideoTap,
    this.onRefreshPlaylist,
    this.onAddSubtitle,
  });

  final ValueChanged<int> onNavigate;
  final Player player;
  final VideoController videoController;
  final VideoItem? video;
  final bool isFavorite;
  final bool isWatchLater;

  /// Position (seconds) to resume from when the video opens, if any.
  final int? resumeFromSeconds;

  /// Saved subtitle/audio preferences for this video, restored after the media
  /// opens (Tasks 16 & 14). Null when none stored.
  final PlaybackPrefsRow? playbackPrefs;

  /// Persisted playback settings (brightness, volume, speed, etc.).
  final PlaybackSettings? playbackSettings;

  /// Called when playback settings are changed by the user (e.g. brightness slider).
  final ValueChanged<PlaybackSettings>? onPlaybackSettingsChanged;

  /// Reports playback progress (current position, total duration) so it can be
  /// persisted for Continue Watching.
  final void Function(int positionSeconds, int durationSeconds)? onProgress;
  final VoidCallback? onToggleFavorite;
  final VoidCallback? onToggleWatchLater;
  final VoidCallback? onPiPToggle;

  /// Explicit "leave the player" action (back / close buttons): stops playback
  /// and returns to the library without entering Picture-in-Picture. When null,
  /// falls back to stopping locally and navigating home.
  final VoidCallback? onExitPlayer;

  /// Plays the next / previous video in the playback queue. Null when there is
  /// no next/previous item (boundary), which disables the button.
  final VoidCallback? onNext;
  final VoidCallback? onPrevious;

  /// Called when user clicks "Add Subtitle" to load an external subtitle file.
  final VoidCallback? onAddSubtitle;

  /// When the current queue is a playlist, these drive the right-side sidebar:
  /// [playlistTitle] is the header, [playlistVideos] the entries (in order),
  /// [currentPlaylistIndex] the highlighted row, and [onPlaylistVideoTap] fires
  /// with the tapped index. When [playlistVideos] is null the sidebar is hidden.
  final String? playlistTitle;
  final List<VideoItem>? playlistVideos;
  final int? currentPlaylistIndex;

  /// True while the playlist is still streaming in (shows a loading row).
  final bool playlistLoading;
  final ValueChanged<int>? onPlaylistVideoTap;

  /// Re-fetches the playlist (refreshes videos/thumbnails). Null hides the
  /// sidebar's refresh button (e.g. for local playlists, which can't refresh).
  final VoidCallback? onRefreshPlaylist;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();

  /// Called by the app shell whenever it loads a video directly into the shared
  /// player without going through [PlayerScreen._loadVideo] (i.e. the PiP
  /// keepView path in [_loadIntoPlayer]). Keeps the static fast-path ID in sync
  /// so a subsequent [PlayerScreen] mount knows the media is already loaded and
  /// must not restart it.
  static void markVideoLoaded(String? videoId) {
    _PlayerScreenState._loadedVideoId = videoId;
  }
}

class _PlayerScreenState extends State<PlayerScreen> {
  /// Id of the video currently open in the shared player. Lets a freshly
  /// mounted PlayerScreen (e.g. when returning from Picture-in-Picture) tell
  /// whether the media is already loaded and just keep playing, instead of
  /// re-opening it and restarting from the resume point.
  static String? _loadedVideoId;

  bool _isPlaying = false;
  bool _isMuted = false;
  bool _isFullscreen = false;
  final bool _isPiP = false;
  double _volume = 75;
  double _brightness = 0.8;
  // Session-sticky playback rate: the chosen speed carries over to the next
  // video within the session (Next/Previous/sidebar) so the user doesn't have
  // to re-set it each time. Not persisted across app restarts — starts at 1x.
  double _playbackSpeed = 1.0;
  // Per-video subtitle/audio preferences (Tasks 16 & 14). Restored after the
  // media opens and persisted whenever the user changes a track or the offset.
  String? _subtitleFile; // external subtitle file path, if one was added
  String? _subId; // selected embedded subtitle track id
  int _subtitleOffsetMs = 0; // subtitle delay (+) / advance (-) in milliseconds
  String? _audioTrackId; // selected audio track id
  // Manual video-quality cap for network/URL playback (0 = Auto / best ≤1080p).
  // Changing it re-resolves the stream at that height and resumes in place.
  int _maxHeight = 0;
  // When a reload should resume at a specific position (e.g. after a quality
  // switch) rather than the saved resume point, this holds that position.
  int? _resumeOverrideSeconds;
  // Adaptive quality: while true (the user is on "Auto"), repeated rebuffering
  // auto-steps the stream down to a lower resolution so playback stays smooth.
  // Manually pinning a specific resolution turns this off.
  bool _adaptiveQuality = true;
  // Timestamps of recent buffering stalls, used to detect a struggling network.
  final List<DateTime> _stallTimes = [];
  // When the last automatic downscale happened — a cooldown so the new (lower)
  // stream gets time to settle before we consider dropping again.
  DateTime? _lastDownscale;
  String _aspectRatio = 'Default';
  double _zoom = 1.0;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  // Live position mirror for the seek bar / time label. Updated on every mpv
  // position tick and by the smooth ticker WITHOUT setState, so only the
  // progress row repaints instead of the whole PlayerScreen tree (Task 1 perf).
  final ValueNotifier<Duration> _positionNotifier = ValueNotifier(Duration.zero);
  bool _isLoading = false;
  // False until the newly loaded video's frames start flowing. Keeps an opaque
  // black backdrop over the shared video surface so the *previous* video's last
  // frame never flashes during a switch (Next/Previous/sidebar/playlist open).
  bool _firstFrameReady = false;
  String? _loadError;
  String? _loadingLabel;

  StreamSubscription<bool>? _playingSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<Tracks>? _tracksSub;
  StreamSubscription<Track>? _trackSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<bool>? _bufferingSub;

  // Watchdog for network streams: if a resolved video never produces its first
  // frame (a dead/revoked signed URL that mpv silently fails to open — the
  // "black screen, duration --:--" bug), auto-retry once with a fresh resolve,
  // then surface a real error instead of a silent black screen.
  Timer? _startWatchdog;
  // Smooth progress-bar ticker (Task 11). mpv's `time-pos` stream can arrive at
  // ~1s granularity, making the slider jump in 1-second steps. This timer polls
  // the live player position a few times a second while playing so the bar and
  // time label advance smoothly. The 3s DB-write throttle (in main.dart) is
  // unaffected — this only updates the in-memory UI position.
  Timer? _progressTicker;
  int _startAttempt = 0;
  String? _attemptVideoId; // resets _startAttempt when the video changes
  String? _pageUrl; // pre-resolution page URL, for cache eviction on retry
  bool _retryInFlight = false; // guards against double-firing during a retry

  // Available + currently-selected audio/subtitle tracks (local videos only).
  late Tracks _tracks = widget.player.state.tracks;
  late Track _activeTrack = widget.player.state.track;

  VideoItem? get _video => widget.video;

  /// Track controls (subtitle/audio) are only meaningful for local files; the
  /// network/YouTube pipeline attaches a single muxed/DASH stream.
  bool get _isLocalVideo => widget.video?.sourceType == VideoSourceType.local;

  /// True when the current source is a resolvable network URL (YouTube/social),
  /// i.e. one whose stream quality we can re-resolve. Gates the quality menu.
  bool get _isResolvableNetwork {
    final url = _pageUrl;
    return url != null && YtDlpService.needsResolving(url);
  }

  /// Switches the network stream to a new max-height quality cap and resumes
  /// from the current position. [height] of 0 means Auto (best ≤1080p).
  /// A manual pick (height > 0) disables adaptive auto-downscaling; choosing
  /// Auto re-enables it.
  Future<void> _setQuality(int height) async {
    if (!_isResolvableNetwork) return;
    _adaptiveQuality = height <= 0;
    _stallTimes.clear();
    _lastDownscale = null;
    if (height == _maxHeight) {
      setState(() {}); // refresh the menu check mark even if no reload needed
      return;
    }
    // Remember where we are so the reload resumes in place, not at the old
    // saved resume point.
    _resumeOverrideSeconds = widget.player.state.position.inSeconds;
    setState(() => _maxHeight = height);
    if (mounted) {
      showAppSnackBar(context, 'Switching to ${YtDlpService.qualityLabel(height)}…');
    }
    await _loadVideo();
  }

  /// Lowest resolution adaptive downscaling will drop to — below this, quality
  /// loss outweighs the smoothness gain, so we stop stepping down.
  static const int _adaptiveFloor = 360;

  /// The next lower step in the adaptive ladder below [current] (0 = Auto/best),
  /// or null when already at the floor.
  int? _nextLowerHeight(int current) {
    const ladder = [720, 480, _adaptiveFloor];
    if (current <= 0) return ladder.first; // Auto/best → first step down
    for (final h in ladder) {
      if (h < current) return h;
    }
    return null; // at or below the floor
  }

  /// Handles a buffering event from the player. While on adaptive (Auto)
  /// quality, three stalls within a 30s window mean the network can't sustain
  /// the current resolution, so we step down one level.
  void _onBuffering(bool buffering) {
    if (!buffering || !mounted) return;
    if (!_adaptiveQuality || !_isResolvableNetwork) return;
    if (!_firstFrameReady) return; // ignore normal start-up buffering
    final now = DateTime.now();
    // Give a freshly-downscaled stream time to settle before counting again.
    if (_lastDownscale != null &&
        now.difference(_lastDownscale!).inSeconds < 25) {
      return;
    }
    _stallTimes.add(now);
    _stallTimes.removeWhere((t) => now.difference(t).inSeconds > 30);
    if (_stallTimes.length >= 3) _autoDownscale();
  }

  /// Steps the adaptive stream down one quality level and resumes in place.
  void _autoDownscale() {
    final next = _nextLowerHeight(_maxHeight);
    if (next == null) return; // already at the floor — nothing smoother to try
    _stallTimes.clear();
    _lastDownscale = DateTime.now();
    _resumeOverrideSeconds = widget.player.state.position.inSeconds;
    setState(() => _maxHeight = next);
    if (mounted) {
      showAppSnackBar(
          context, 'Slow network — lowered quality to ${YtDlpService.qualityLabel(next)}');
    }
    _loadVideo();
  }

  @override
  void initState() {
    super.initState();
    _isPlaying = widget.player.state.playing;

    // Load persisted settings (volume + brightness only). Playback speed is
    // intentionally NOT restored — every video starts at 1x.
    if (widget.playbackSettings != null) {
      _brightness = widget.playbackSettings!.brightness;
      _volume = widget.playbackSettings!.volume;
    }
    // Preserve audio pitch when speeding up/slowing down (like YouTube). This
    // is mpv's default, but we set it explicitly so high speeds never sound
    // chipmunk-ish.
    try {
      final np = widget.player.platform as NativePlayer;
      np.setProperty('audio-pitch-correction', 'yes');
    } catch (_) {}
    // Re-assert the boost limiter for the restored volume (mpv drops the `af`
    // chain on a new file, so force a re-apply by clearing the cached flag).
    _limiterOn = false;
    _applyVolumeLimiter(_volume);
    // Re-assert aspect/zoom so the shared mpv instance matches this screen's
    // state (mpv can retain overrides from a previously played video).
    _mpv?.setProperty('video-aspect-override', kAspectRatios[_aspectRatio] ?? '-1');
    _mpv?.setProperty(
      'video-zoom',
      (math.log(_zoom) / math.ln2).toStringAsFixed(4),
    );
    _playingSub = widget.player.stream.playing.listen((playing) {
      if (mounted) {
        setState(() => _isPlaying = playing);
        // Re-assert the chosen rate whenever playback (re)starts — mpv can
        // reset speed to 1× on a new file, and this keeps UI and audio/video
        // in sync.
        if (playing && _playbackSpeed != 1.0) {
          widget.player.setRate(_playbackSpeed);
        }
      }
    });
    _positionSub = widget.player.stream.position.listen((pos) {
      if (mounted) {
        _position = pos;
        // Progress-only update → scoped repaint via the notifier, no setState.
        _positionNotifier.value = pos;
        // First real position tick means the new video is decoding — revealing
        // the surface IS a genuine one-time state change, so setState here only.
        if (pos > Duration.zero && !_firstFrameReady) {
          setState(() => _firstFrameReady = true);
        }
      }
      // The stream is alive — cancel the failed-start watchdog and reset retries.
      if (pos > Duration.zero) {
        _startWatchdog?.cancel();
        _startAttempt = 0;
      }
      if (_duration.inSeconds > 0) {
        widget.onProgress?.call(pos.inSeconds, _duration.inSeconds);
      }
    });
    // mpv reports stream/demuxer/HTTP errors here. Filter for actual failures:
    // non-fatal warnings (like missing codec libs that still play) should not
    // trigger the error overlay. Only show an error if we're not producing frames
    // or playback is stalled.
    _errorSub = widget.player.stream.error.listen((msg) {
      if (!mounted || _loadError != null) return;
      if (!_firstFrameReady) {
        // Failed before the first frame — try the silent re-resolve path.
        _onStartFailed('Playback error.');
      } else {
        // Playback had started, but check if it actually died. Wait 500ms to
        // confirm it's not a transient warning — if the player is still advancing,
        // the error was non-fatal.
        Future.delayed(const Duration(milliseconds: 500), () {
          if (mounted && !_isPlaying && !_firstFrameReady) {
            _onPlaybackFailed('Playback stopped unexpectedly.');
          }
        });
      }
    });
    _durationSub = widget.player.stream.duration.listen((dur) {
      if (mounted) setState(() => _duration = dur);
    });
    // Poll live position ~4x/sec for a smooth progress bar between the coarser
    // position-stream events. Only repaints while playing and when the value
    // actually advanced past the last rendered second-fraction (Task 11).
    _progressTicker =
        Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted || !_isPlaying) return;
      final live = widget.player.state.position;
      if (live != _position) {
        _position = live;
        _positionNotifier.value = live; // scoped repaint, no full setState
      }
    });
    // Keep available + selected audio/subtitle tracks current for the menus.
    _tracksSub = widget.player.stream.tracks.listen((t) {
      if (mounted) setState(() => _tracks = t);
    });
    _trackSub = widget.player.stream.track.listen((t) {
      if (mounted) setState(() => _activeTrack = t);
    });
    // Network-adaptive quality: each rebuffering stall is a sign the connection
    // can't keep up. Repeated stalls in a short window auto-drop the resolution.
    _bufferingSub = widget.player.stream.buffering.listen(_onBuffering);

    // If the shared player is already playing this exact video (e.g. we're
    // returning from Picture-in-Picture), adopt its current position instead of
    // re-opening the media — re-opening would restart playback from the resume
    // point.
    // Fast path: the shared player is already playing this exact video (e.g.
    // returning from PiP). Adopt the current position instead of re-opening,
    // which would restart from the resume point.
    //
    // The check is intentionally wide — duration may briefly read zero right
    // after a playlist advance inside PiP (media_kit events are async), so we
    // also pass when the player is actively playing or has a non-zero position.
    final alreadyLoaded = _loadedVideoId != null &&
        _loadedVideoId == widget.video?.id &&
        (widget.player.state.duration > Duration.zero ||
            widget.player.state.playing ||
            widget.player.state.position > Duration.zero);
    if (alreadyLoaded) {
      _position = widget.player.state.position;
      _duration = widget.player.state.duration;
      _isLoading = false;
      _firstFrameReady = true; // already playing this video — no flash risk
      _pageUrl = widget.video?.filePath; // restore so quality/subtitle menus work after PiP re-mount
    } else {
      _loadVideo();
    }

    // First-run keyboard-shortcuts overlay: show once on a new device, then
    // persist the "seen" flag so it never auto-pops again.
    final settings = widget.playbackSettings;
    if (settings != null && !settings.shortcutsIntroSeen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showKeyboardShortcutsDialog(context);
        widget.onPlaybackSettingsChanged
            ?.call(settings.copyWith(shortcutsIntroSeen: true));
      });
    }
  }

  @override
  void didUpdateWidget(PlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.video?.id != widget.video?.id) {
      _loadVideo();
    }
  }

  Future<void> _loadVideo() async {
    final video = _video;
    if (video == null) return;

    // A new video clears the auto-retry counter; a retry of the SAME video keeps
    // it so we only re-resolve once before giving up.
    if (_attemptVideoId != video.id) {
      _attemptVideoId = video.id;
      _startAttempt = 0;
      // A brand-new video starts fresh on Auto/adaptive quality. (A same-video
      // reload — e.g. a quality switch or auto-downscale — keeps the choice.)
      _maxHeight = 0;
      _adaptiveQuality = true;
      _stallTimes.clear();
      _lastDownscale = null;
    }
    _pageUrl = video.filePath;
    _startWatchdog?.cancel();
    _retryInFlight = false;

    // Stop the previous stream immediately so its audio doesn't keep playing
    // while the next video is being resolved (yt-dlp can take a few seconds).
    // Without this, switching via Next/Previous or the sidebar leaves the old
    // audio audible until the new media opens.
    unawaited(widget.player.stop());

    // Mark this video as the one loaded into the shared player. Cleared on any
    // failure below so a later mount knows to re-open rather than assume it's
    // playing.
    _loadedVideoId = video.id;

    setState(() {
      _isLoading = true;
      _firstFrameReady = false; // hide the surface until the new frame flows
      _loadError = null;
      _loadingLabel = null;
      // Speed/aspect/zoom are session-sticky and intentionally NOT reset here —
      // they're re-asserted onto the new file via _reassertPlaybackState().
      _position = Duration.zero;
      _duration = Duration.zero;
    });

    try {
      String? path = video.filePath;
      if (path == null || path.isEmpty) {
        _loadedVideoId = null;
        if (mounted) {
          setState(() {
            _isLoading = false;
            _loadError = 'No video path provided.';
          });
        }
        return;
      }

      final isNetworkUrl = path.startsWith('http://') || path.startsWith('https://');

      if (isNetworkUrl) {
        // Resolve YouTube / social-media URLs to a direct stream URL via yt-dlp.
        String? audioUrl;
        if (YtDlpService.needsResolving(path)) {
          if (mounted) setState(() => _loadingLabel = 'Resolving video URL…');
          // Honest progress feedback while yt-dlp works: no fake percentages —
          // just the elapsed time, with reassurance that escalates the longer
          // the resolve takes (cache hits return before the first tick).
          final resolveStart = DateTime.now();
          final labelTicker = Timer.periodic(const Duration(seconds: 1), (_) {
            if (!mounted || _loadingLabel == null) return;
            final secs = DateTime.now().difference(resolveStart).inSeconds;
            final label = secs >= 15
                ? 'Still resolving (${secs}s) — almost there…'
                : secs >= 6
                    ? 'Still resolving (${secs}s) — slow network or long video…'
                    : 'Resolving video URL… ${secs}s';
            if (label != _loadingLabel) {
              setState(() => _loadingLabel = label);
            }
          });
          try {
            final resolved =
                await YtDlpService.resolveQuality(path, _maxHeight);
            path = resolved.videoUrl;
            audioUrl = resolved.audioUrl;
          } on YtDlpException catch (e) {
            _loadedVideoId = null;
            if (mounted) {
              setState(() {
                _isLoading = false;
                _loadingLabel = null;
                // Translate raw yt-dlp stderr into plain language; the raw
                // text stays visible in the overlay's small detail tier.
                _loadError = friendlyPlaybackError(e.message).overlayText;
              });
            }
            return;
          } finally {
            labelTicker.cancel();
          }
        }

        if (mounted) setState(() => _loadingLabel = null);

        // Size the demuxer cache for network playback before opening (Tasks 2/10).
        _applyBufferProfile(network: true);

        // Open the video (or combined) stream first, paused, so the backend
        // demuxes headers and we have a loaded file to attach audio to.
        await widget.player.open(Media(path), play: false);

        // YouTube/DASH delivers audio as a separate stream. Attach it with
        // mpv's `audio-add` command, where the URL is a positional argument —
        // unlike loadfile's comma-separated `audio-file` option, this is safe
        // for googlevideo URLs that contain commas (e.g. the &mn= parameter).
        if (audioUrl != null) {
          await _attachExternalAudio(audioUrl);
        }

        widget.player.setVolume(_volume);
        await widget.player.play();
        _reassertPlaybackState();
        await _seekToResume();
        if (mounted) setState(() => _isLoading = false);
        unawaited(_restorePrefs());
        // Watch for a stream that resolves but never starts (revoked URL etc.).
        _armStartWatchdog();
        // Pre-warm 720p and 480p quality levels in the background (fire-and-forget)
        // so manual quality switches feel instant. Delayed to avoid competing with
        // the initial video load. Only runs on Auto (height=0); manual quality
        // picks already know their URL.
        if (_maxHeight == 0) {
          final pageUrlForWarm = _pageUrl;
          if (pageUrlForWarm != null) {
            Future.delayed(const Duration(seconds: 4), () {
              YtDlpService.prewarmQualities(pageUrlForWarm);
            });
          }
        }
      } else if (File(path).existsSync()) {
        _applyBufferProfile(network: false);
        await widget.player.open(Media(path));
        widget.player.setVolume(_volume);
        await widget.player.play();
        _reassertPlaybackState();
        await _seekToResume();
        if (mounted) setState(() => _isLoading = false);
        unawaited(_restorePrefs());
      } else {
        _loadedVideoId = null;
        if (mounted) {
          setState(() {
            _isLoading = false;
            // A missing local path is most often an external/removable drive
            // that's been unplugged. Give a clearer hint than a raw path error.
            _loadError =
                'Video file not available.\nIf it\'s on an external drive, '
                'reconnect the drive and try again.\n\n$path';
          });
        }
      }
    } catch (e) {
      _loadedVideoId = null;
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadError = friendlyPlaybackError(e.toString()).overlayText;
        });
      }
    }
  }

  /// Arms a watchdog that fires if a freshly-opened network stream produces no
  /// first frame within a generous window — the signature of a resolved-but-dead
  /// signed URL that mpv fails to open silently. 20s comfortably clears a slow
  /// network/buffering start; a working stream cancels it on its first frame.
  void _armStartWatchdog() {
    _startWatchdog?.cancel();
    _startWatchdog = Timer(const Duration(seconds: 20), () {
      if (!mounted || _firstFrameReady || _loadError != null) return;
      _onStartFailed('The video didn’t start.');
    });
  }

  /// Handles a stream that resolved but never started playing. Once, silently:
  /// evict the (likely stale) cached resolve and re-resolve from scratch — a
  /// fresh signed URL almost always plays. If a retry also fails, surface a real
  /// error with Retry / Skip instead of a silent black screen.
  void _onStartFailed(String reason) {
    _startWatchdog?.cancel();
    if (!mounted || _firstFrameReady || _loadError != null || _retryInFlight) {
      return;
    }
    final url = _pageUrl;
    if (_startAttempt < 1 && url != null && YtDlpService.needsResolving(url)) {
      _startAttempt++;
      _retryInFlight = true;
      // Drop the bad cached URL, then reload — _loadVideo re-resolves fresh.
      YtDlpService.invalidate(url).whenComplete(() {
        if (mounted && !_firstFrameReady) _loadVideo();
      });
      return;
    }
    final isLocal = _pageUrl == null || !YtDlpService.needsResolving(_pageUrl!);
    final hint = isLocal
        ? 'The video codec may not be supported or the file may be corrupted.'
        : 'The stream link may have expired or been blocked.';
    setState(() {
      _isLoading = false;
      _loadedVideoId = null;
      _loadError = '$reason\n$hint';
    });
  }

  /// Handles a failure that happens AFTER playback has started (video track
  /// dies, stream expires mid-play, etc.). Stops the shared player so audio
  /// can't keep playing over a frozen picture, then shows the same Retry/Skip
  /// overlay used for start failures — keeping playback state consistent and
  /// preserving the existing recovery paths (Task 17).
  void _onPlaybackFailed(String reason) {
    if (!mounted || _loadError != null) return;
    _startWatchdog?.cancel();
    unawaited(widget.player.stop());
    final isLocal = _pageUrl == null || !YtDlpService.needsResolving(_pageUrl!);
    final hint = isLocal
        ? 'The video track failed. Check if the codec is supported.'
        : 'The stream link may have expired or been blocked.';
    setState(() {
      _isLoading = false;
      _firstFrameReady = false;
      _loadedVideoId = null;
      _loadError = '$reason\n$hint';
    });
  }

  /// Manual retry from the error overlay: clear the failure state, reset the
  /// auto-retry budget, and re-resolve from scratch.
  void _retryLoad() {
    _startAttempt = 0;
    if (_pageUrl != null && YtDlpService.needsResolving(_pageUrl!)) {
      YtDlpService.invalidate(_pageUrl!).whenComplete(() {
        if (mounted) _loadVideo();
      });
    } else {
      _loadVideo();
    }
  }

  /// Applies an mpv buffering profile sized for the source (Tasks 2 & 10).
  ///
  /// For network/URL playback we keep ~15s of read-ahead (target) with room to
  /// grow to ~20s, allow the demuxer a generous byte budget, and enable
  /// cache-pause so a network dip rebuffers and resumes *with audio and video
  /// in sync* instead of letting audio run ahead of a stalled picture. Initial
  /// playback still starts fast (no initial cache-pause wait). Local files don't
  /// need any of this, so they get mpv's lightweight default.
  void _applyBufferProfile({required bool network}) {
    final np = _mpv;
    if (np == null) return;
    try {
      if (network) {
        np.setProperty('cache', 'yes');
        np.setProperty('cache-secs', '20');
        np.setProperty('demuxer-readahead-secs', '15');
        np.setProperty('demuxer-max-bytes', '96MiB');
        // Keep some demuxed data behind the playhead for smooth backward seeks.
        np.setProperty('demuxer-max-back-bytes', '48MiB');
        // Rebuffer on underrun (keeps A/V in sync); start fast on first play.
        np.setProperty('cache-pause', 'yes');
        np.setProperty('cache-pause-wait', '1');
        np.setProperty('cache-pause-initial', 'no');
        np.setProperty('network-timeout', '20');
      } else {
        np.setProperty('cache', 'auto');
        np.setProperty('cache-pause', 'yes');
      }
    } catch (_) {}
  }

  /// Attaches an external audio track for YouTube DASH video-only streams.
  /// Waits until the main file has loaded (so mpv has a target for the track),
  /// then runs `audio-add` with the URL as a positional argument — commas in
  /// the URL are safe this way. Retries up to 3 times in case mpv isn't fully
  /// ready the moment duration first appears.
  Future<void> _attachExternalAudio(String audioUrl) async {
    for (var i = 0; i < 60; i++) {
      if (!mounted) return;
      final state = widget.player.state;
      if (state.duration > Duration.zero || state.playing) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final nativePlayer = widget.player.platform as NativePlayer;
        await nativePlayer.command(['audio-add', audioUrl, 'select']);
        return;
      } catch (_) {
        if (attempt < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
    }
    // All retries failed — video plays without separate audio track.
  }

  /// Seeks to the saved resume position once playback has started. Waits
  /// briefly for the backend to report a non-zero duration so the seek is not
  /// clamped away on slow-opening (e.g. network) media.
  Future<void> _seekToResume() async {
    // A quality switch sets _resumeOverrideSeconds so we resume exactly where
    // the user was, rather than the (possibly older) saved resume point.
    final resume = _resumeOverrideSeconds ?? widget.resumeFromSeconds;
    _resumeOverrideSeconds = null;
    if (resume == null || resume <= 0) return;
    for (var i = 0; i < 20 && widget.player.state.duration == Duration.zero; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!mounted) return;
    await widget.player.seek(Duration(seconds: resume));
  }

  @override
  void dispose() {
    _playingSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _tracksSub?.cancel();
    _trackSub?.cancel();
    _errorSub?.cancel();
    _bufferingSub?.cancel();
    _startWatchdog?.cancel();
    _progressTicker?.cancel();
    _positionNotifier.dispose();
    // Don't leave the OS window stuck in fullscreen if the player is torn down
    // (e.g. navigating away) while still fullscreen.
    if (_isFullscreen) windowManager.setFullScreen(false);
    super.dispose();
  }

  void _togglePlay() {
    setState(() => _isPlaying = !_isPlaying);
    widget.player.playOrPause();
  }

  void _seekForward() {
    widget.player.seek(_position + const Duration(seconds: 10));
  }

  void _seekBackward() {
    widget.player.seek(_position - const Duration(seconds: 10));
  }

  /// Applies a playback rate for the CURRENT video only. The chosen speed is
  /// not persisted, so the next video still starts at 1x.
  void _setSpeed(double v) {
    setState(() => _playbackSpeed = v);
    widget.player.setRate(v);
  }

  /// Steps to the next/previous speed in [kSpeedSteps] (YouTube's '<' / '>').
  void _stepSpeed(int direction) {
    var idx = kSpeedSteps.indexWhere((s) => (s - _playbackSpeed).abs() < 0.001);
    if (idx < 0) idx = kSpeedSteps.indexOf(1.0);
    final next = (idx + direction).clamp(0, kSpeedSteps.length - 1);
    if (next != idx) _setSpeed(kSpeedSteps[next]);
  }

  /// The shared player's underlying mpv handle, used for video-zoom and
  /// aspect-override (the same engine VLC drives). Null on unsupported builds.
  NativePlayer? get _mpv {
    final platform = widget.player.platform;
    return platform is NativePlayer ? platform : null;
  }

  /// Re-applies the session-sticky playback state (speed, aspect ratio, zoom)
  /// onto the freshly-opened media. mpv resets rate/aspect/zoom on every new
  /// file, so without this a chosen speed/aspect/zoom would silently revert on
  /// Next/Previous or a quality switch (Task 4).
  void _reassertPlaybackState() {
    widget.player.setRate(_playbackSpeed);
    _mpv?.setProperty(
        'video-aspect-override', kAspectRatios[_aspectRatio] ?? '-1');
    _mpv?.setProperty(
        'video-zoom', (math.log(_zoom) / math.ln2).toStringAsFixed(4));
  }

  /// Applies a VLC-style aspect-ratio override. 'Default' restores the source
  /// ratio (mpv '-1').
  void _setAspectRatio(String name) {
    final value = kAspectRatios[name] ?? '-1';
    setState(() => _aspectRatio = name);
    _mpv?.setProperty('video-aspect-override', value);
  }

  /// Applies a VLC-style zoom multiplier. mpv `video-zoom` is logarithmic
  /// (log2 of the factor), so 1x→0, 2x→1, 4x→2.
  void _setZoom(double factor) {
    setState(() => _zoom = factor);
    final log2 = math.log(factor) / math.ln2;
    _mpv?.setProperty('video-zoom', log2.toStringAsFixed(4));
  }

  void _setAudioTrack(AudioTrack track) {
    try {
      widget.player.setAudioTrack(track);
      _audioTrackId = track.id;
      _persistPrefs();
    } catch (e) {
      debugPrint('[PlayerScreen] Error setting audio track: $e');
    }
  }

  void _setSubtitleTrack(SubtitleTrack track) {
    try {
      widget.player.setSubtitleTrack(track);
      // Choosing an embedded track supersedes any external subtitle file.
      _subId = track.id;
      _subtitleFile = null;
      _persistPrefs();
    } catch (e) {
      debugPrint('[PlayerScreen] Error setting subtitle track: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Subtitle offset (Task 14) + preference persistence (Task 16)
  // ---------------------------------------------------------------------------

  /// Pushes the current subtitle delay to mpv. `sub-delay` is in seconds; a
  /// positive value delays subtitles, a negative value advances them.
  void _applySubDelay() {
    _mpv?.setProperty('sub-delay', (_subtitleOffsetMs / 1000).toStringAsFixed(3));
  }

  /// Nudges the subtitle offset by [deltaMs] (Task 14). Reapplies to mpv,
  /// refreshes the UI, and persists the new value.
  void _nudgeSubtitleOffset(int deltaMs) {
    try {
      setState(() => _subtitleOffsetMs += deltaMs);
      _applySubDelay();
      _persistPrefs();
    } catch (e) {
      debugPrint('[PlayerScreen] Error nudging subtitle offset: $e');
    }
  }

  void _resetSubtitleOffset() {
    try {
      setState(() => _subtitleOffsetMs = 0);
      _applySubDelay();
      _persistPrefs();
    } catch (e) {
      debugPrint('[PlayerScreen] Error resetting subtitle offset: $e');
    }
  }

  /// Loads an external subtitle file and applies it to the player.
  ///
  /// Opens the file picker OUT-OF-PROCESS via PowerShell so it can never crash
  /// the Flutter engine (the in-process native picker crashes on this build).
  /// A TopMost owner form keeps the dialog IN FRONT of the ViStream window. The
  /// actual subtitle load is deferred off the current frame so the UI never
  /// freezes.
  Future<void> _loadExternalSubtitle() async {
    String path = '';
    try {
      // Backstop only — the user can take as long as they want browsing;
      // this guards against the picker process itself deadlocking (e.g. STA
      // thread issues) rather than rushing a slow human.
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-STA',
        '-Command',
        r'''
Add-Type -AssemblyName System.Windows.Forms
$owner = New-Object System.Windows.Forms.Form
$owner.TopMost = $true
$owner.ShowInTaskbar = $false
$owner.Opacity = 0
$owner.Show()
$owner.Activate()
$d = New-Object System.Windows.Forms.OpenFileDialog
$d.Title  = "Select Subtitle File"
$d.Filter = "Subtitle files (*.srt;*.vtt;*.ass;*.ssa;*.sub;*.sbv)|*.srt;*.vtt;*.ass;*.ssa;*.sub;*.sbv|All files (*.*)|*.*"
$result = $d.ShowDialog($owner)
$owner.Close()
if ($result -eq [System.Windows.Forms.DialogResult]::OK) { [Console]::Out.Write($d.FileName) }
''',
      ]).timeout(const Duration(minutes: 10));
      if (result.exitCode != 0) {
        // Non-zero exit with empty output means the script itself failed
        // (e.g. execution policy blocked on a locked-down machine) — distinct
        // from the user simply clicking Cancel, which exits 0 with no output.
        debugPrint('[PlayerScreen] Subtitle picker exited ${result.exitCode}: ${result.stderr}');
        if (mounted) {
          showAppSnackBar(context, 'File picker failed to open — check PowerShell script execution is allowed');
        }
        return;
      }
      path = result.stdout.toString().trim();
    } on TimeoutException {
      debugPrint('[PlayerScreen] Subtitle picker timed out');
      if (mounted) showAppSnackBar(context, 'File picker timed out');
      return;
    } catch (e) {
      debugPrint('[PlayerScreen] Subtitle picker error: $e');
      if (mounted) showAppSnackBar(context, 'Could not open file picker');
      return;
    }
    if (path.isEmpty || !mounted) return;

    // Apply the track off the current frame so the UI never freezes/crashes.
    // Use mpv's native `sub-add` command with the path as a positional argument
    // (same proven approach as `audio-add` above) — this loads a Windows file
    // path reliably, where SubtitleTrack.uri() can silently fail.
    unawaited(
      Future.delayed(Duration.zero, () async {
        try {
          final np = _mpv;
          if (np != null) {
            await np.command(['sub-add', path, 'select']);
          } else {
            await widget.player.setSubtitleTrack(SubtitleTrack.uri(path));
          }
          if (!mounted) return;
          setState(() {
            _subtitleFile = path;
            _subId = null;
          });
          showAppSnackBar(context, 'Subtitle loaded');
          _persistPrefs();
        } catch (e) {
          debugPrint('[PlayerScreen] Subtitle apply error: $e');
          if (mounted) showAppSnackBar(context, 'Could not load subtitle');
        }
      }),
    );
  }

  /// Opens the online subtitle search dialog (local files only) and loads the
  /// chosen subtitle via mpv sub-add — same path as Load External Subtitle.
  Future<void> _loadOnlineSubtitle() async {
    if (!_isLocalVideo || !mounted) return;
    final video = _video;
    if (video == null) return;

    // Pre-fill the search box with a cleaned version of the video title.
    final query = _cleanSubtitleQuery(video.displayName);

    final path = await showDialog<String>(
      context: context,
      builder: (ctx) => _OnlineSubtitleSearchDialog(initialQuery: query),
    );
    if (path == null || !mounted) return;

    unawaited(
      Future.delayed(Duration.zero, () async {
        try {
          final np = _mpv;
          if (np != null) {
            await np.command(['sub-add', path, 'select']);
          } else {
            await widget.player.setSubtitleTrack(SubtitleTrack.uri(path));
          }
          if (!mounted) return;
          setState(() {
            _subtitleFile = path;
            _subId = null;
          });
          showAppSnackBar(context, 'Subtitle loaded');
          _persistPrefs();
        } catch (e) {
          debugPrint('[PlayerScreen] Online subtitle apply error: $e');
          if (mounted) showAppSnackBar(context, 'Could not load subtitle');
        }
      }),
    );
  }

  /// Strips year, quality tags and file extension to get a clean search query.
  static String _cleanSubtitleQuery(String raw) {
    var s = raw;
    final dot = s.lastIndexOf('.');
    if (dot > 0 && s.length - dot <= 5) s = s.substring(0, dot);
    s = s.replaceAll(RegExp(
      r'\b(1080p?|720p?|480p?|4k|uhd|blu[- ]?ray|web[- ]?(?:dl|rip)|'
      r'dvdrip|hdtv|hdrip|x26[45]|hevc|xvid|aac|ac3|dts|extended|'
      r'theatrical|remaster(?:ed)?|proper|repack|s\d{2}e\d{2})\b',
      caseSensitive: false,
    ), ' ');
    s = s.replaceAll(RegExp(r'[._\-\[\]()+]+'), ' ').trim();
    s = s.replaceAll(RegExp(r'\s+'), ' ');
    return s;
  }

  /// Persists subtitle/audio preferences directly to database (best-effort).
  void _persistPrefs() {
    if (widget.video == null) return;
    // Fire-and-forget; never block playback on persistence.
    unawaited(
      Future.microtask(() async {
        try {
          await LibraryStore.instance.savePlaybackPrefs(
            widget.video!,
            subtitleFile: _subtitleFile,
            subtitleOffsetMs: _subtitleOffsetMs,
            subtitleSettings:
                _subId == null ? null : jsonEncode({'subId': _subId}),
            audioTrackId: _audioTrackId,
          );
        } catch (e) {
          debugPrint('[PlayerScreen] Prefs save skipped: $e');
        }
      }),
    );
  }

  static String? _decodeSubId(String? json) {
    if (json == null || json.isEmpty) return null;
    try {
      final m = jsonDecode(json);
      return m is Map ? m['subId'] as String? : null;
    } catch (_) {
      return null;
    }
  }

  /// Restores the saved subtitle file/track, subtitle offset, and audio track
  /// for the current video once the media's tracks are available (Tasks 16/14).
  Future<void> _restorePrefs() async {
    final prefs = widget.playbackPrefs;
    if (prefs == null) {
      // No saved prefs — start clean so a previous video's choices don't leak.
      _subtitleFile = null;
      _subId = null;
      _audioTrackId = null;
      _subtitleOffsetMs = 0;
      _applySubDelay();
      return;
    }
    final forId = widget.video?.id;
    _subtitleFile = prefs.subtitleFile;
    _subtitleOffsetMs = prefs.subtitleOffsetMs;
    _audioTrackId = prefs.audioTrackId;
    _subId = _decodeSubId(prefs.subtitleSettings);
    _applySubDelay();

    // Wait briefly for the demuxer to expose tracks before selecting.
    for (var i = 0; i < 30; i++) {
      if (!mounted || widget.video?.id != forId) return;
      final t = widget.player.state.tracks;
      if (t.audio.length > 1 || t.subtitle.length > 1) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!mounted || widget.video?.id != forId) return;

    final tracks = widget.player.state.tracks;
    if (_audioTrackId != null) {
      final match = tracks.audio.where((a) => a.id == _audioTrackId);
      if (match.isNotEmpty) widget.player.setAudioTrack(match.first);
    }
    if (_subtitleFile != null &&
        _subtitleFile!.isNotEmpty &&
        !File(_subtitleFile!).existsSync()) {
      // Stale reference — most likely a subtitle downloaded before subtitles
      // were cached permanently (old temp-file path that's since been swept).
      // Clear it instead of silently failing to apply anything, so the pref
      // doesn't keep pointing at a dead path forever.
      debugPrint('[PlayerScreen] Saved subtitle file missing, clearing: $_subtitleFile');
      _subtitleFile = null;
      _persistPrefs();
    }
    if (_subtitleFile != null && _subtitleFile!.isNotEmpty) {
      // Use mpv's native `sub-add` (not SubtitleTrack.uri()) so the restored
      // subtitle registers as a real track in mpv's track list — otherwise it
      // renders correctly but never appears in the subtitle picker menu, since
      // that menu is built from `tracks.subtitle` (same reason the manual
      // load-external/online-search paths use `sub-add` instead of
      // setSubtitleTrack).
      final np = _mpv;
      if (np != null) {
        try {
          await np.command(['sub-add', _subtitleFile!, 'select']);
        } catch (_) {
          await widget.player.setSubtitleTrack(SubtitleTrack.uri(_subtitleFile!));
        }
      } else {
        await widget.player.setSubtitleTrack(SubtitleTrack.uri(_subtitleFile!));
      }
    } else if (_subId != null) {
      final match = tracks.subtitle.where((s) => s.id == _subId);
      if (match.isNotEmpty) widget.player.setSubtitleTrack(match.first);
    }
    // mpv can reset sub-delay when a subtitle track changes — reapply.
    if (mounted && widget.video?.id == forId) _applySubDelay();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    // Don't hijack keys while a text field is focused (e.g. an open dialog's
    // input) — let it type/seek-caret normally.
    final focused = FocusManager.instance.primaryFocus?.context?.widget;
    if (focused is EditableText) return KeyEventResult.ignored;

    // Let Ctrl+Arrow bubble up to the app-level Previous/Next shortcuts instead
    // of seeking — plain arrows still seek/adjust volume below.
    if (HardwareKeyboard.instance.isControlPressed) {
      return KeyEventResult.ignored;
    }

    // YouTube-style speed shortcuts: '>' faster, '<' slower. Match both the
    // literal glyph (covers layouts with a dedicated <> key) and the physical
    // period/comma keys with Shift, since event.character is keyboard-layout
    // dependent and would otherwise miss non-US-QWERTY layouts.
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final faster = event.character == '>' ||
        (shift && event.logicalKey == LogicalKeyboardKey.period);
    final slower = event.character == '<' ||
        (shift && event.logicalKey == LogicalKeyboardKey.comma);
    if (faster) {
      _stepSpeed(1);
      return KeyEventResult.handled;
    }
    if (slower) {
      _stepSpeed(-1);
      return KeyEventResult.handled;
    }

    switch (event.logicalKey) {
      case LogicalKeyboardKey.space:
        _togglePlay();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowLeft:
        _seekBackward();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
        _seekForward();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        _setVolume((_volume + 5).clamp(0, kMaxVolume));
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        _setVolume((_volume - 5).clamp(0, kMaxVolume));
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyF:
        _setFullscreen(!_isFullscreen);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.keyM:
        _toggleMute();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.escape:
        if (_isFullscreen) _setFullscreen(false);
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  /// Toggles both the Flutter-level fullscreen layout and the native OS window
  /// fullscreen, so the Windows title bar fades away when [value] is true and
  /// returns when it's false.
  void _setFullscreen(bool value) {
    setState(() => _isFullscreen = value);
    // Best-effort: drive the real OS window into/out of fullscreen so the
    // native title bar is hidden during playback.
    windowManager.setFullScreen(value);
  }

  void _setVolume(double value) {
    setState(() {
      _volume = value;
      _isMuted = value == 0;
    });
    widget.player.setVolume(value);
    _applyVolumeLimiter(value);
    _updatePlaybackSettings();
  }

  /// Above 100% the boost amplifies past unity gain and can clip. Engage a
  /// peak-taming audio filter only while boosting; remove it at/below 100% so
  /// normal-volume audio is untouched. Best-effort — a missing filter never
  /// breaks playback.
  ///
  /// Task 19: the old single brick-wall `alimiter=limit=0.9` limited *constantly*
  /// on loud content, so quiet dialogue came up nicely but music pumped and lost
  /// punch. Instead use a gentle compressor with a high threshold (so music
  /// below the threshold passes through largely untouched and only loud peaks are
  /// eased), followed by a near-unity true-peak limiter as a final clip guard
  /// that rarely engages. Result: dialogue still gains clarity while music keeps
  /// its dynamics.
  bool _limiterOn = false;
  static const String _boostFilterChain =
      'acompressor=threshold=-6dB:ratio=3:attack=10:release=200,'
      'alimiter=limit=0.98:attack=5:release=60';
  void _applyVolumeLimiter(double value) {
    final shouldLimit = value > 100;
    if (shouldLimit == _limiterOn) return;
    _limiterOn = shouldLimit;
    try {
      _mpv?.setProperty('af', shouldLimit ? _boostFilterChain : '');
    } catch (_) {
      // Filter unavailable in this mpv build — leave audio unfiltered.
    }
  }

  void _setBrightness(double value) {
    setState(() => _brightness = value);
    _updatePlaybackSettings();
  }

  /// Persists current playback settings (volume + brightness only). Playback
  /// speed is deliberately excluded so every video starts at 1x; defaultSpeed
  /// is pinned to 1.0.
  void _updatePlaybackSettings() {
    if (widget.playbackSettings == null || widget.onPlaybackSettingsChanged == null) return;
    final updated = widget.playbackSettings!.copyWith(
      volume: _volume,
      brightness: _brightness,
      defaultSpeed: 1.0,
    );
    widget.onPlaybackSettingsChanged!(updated);
  }

  void _toggleMute() {
    setState(() => _isMuted = !_isMuted);
    widget.player.setVolume(_isMuted ? 0 : _volume);
  }

  void _seek(double fraction) {
    if (_duration.inMilliseconds > 0) {
      widget.player.seek(
        Duration(
          milliseconds: (fraction * _duration.inMilliseconds).round(),
        ),
      );
    }
  }

  void _stop() async {
    await widget.player.stop();
    setState(() => _position = Duration.zero);
  }

  /// Leaves the player explicitly (back / close). Delegates to the parent's
  /// exit handler so it stops playback and does NOT enter PiP; falls back to a
  /// local stop + navigate home when no handler is wired.
  void _exit() {
    if (widget.onExitPlayer != null) {
      widget.onExitPlayer!();
    } else {
      _stop();
      widget.onNavigate(0);
    }
  }

  String get _durationLabel {
    if (_duration.inMilliseconds > 0) {
      return _formatDuration(_duration);
    }
    return _video?.duration ?? '--:--';
  }

  String _formatDuration(Duration d) => formatClock(d);

  @override
  Widget build(BuildContext context) {
    final video = _video;

    if (_isFullscreen && video != null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          autofocus: true,
          onKeyEvent: _handleKey,
          child: _VideoArea(
            video: video,
            videoController: widget.videoController,
            isPlaying: _isPlaying,
            isLoading: _isLoading,
            videoReady: _firstFrameReady,
            loadingLabel: _loadingLabel,
            loadError: _loadError,
            positionListenable: _positionNotifier,
            totalDuration: _duration,
            duration: _durationLabel,
            isFullscreen: true,
            isPiP: _isPiP,
            volume: _volume / 100,
            isMuted: _isMuted,
            brightness: _brightness,
            playbackSpeed: _playbackSpeed,
            aspectRatio: _aspectRatio,
            zoom: _zoom,
            onTogglePlay: _togglePlay,
            onSeek: _seek,
            onPrevious: widget.onPrevious,
            onBackward: _seekBackward,
            onForward: _seekForward,
            onNext: widget.onNext,
            onStop: _stop,
            onVolumeChanged: (v) => _setVolume(v * 100),
            onMuteToggle: _toggleMute,
            onBrightnessChanged: _setBrightness,
            onSpeedChanged: _setSpeed,
            onAspectRatioChanged: _setAspectRatio,
            onZoomChanged: _setZoom,
            onFullscreenToggle: () => _setFullscreen(false),
            onPiPToggle: () {
              _setFullscreen(false);
              widget.onPiPToggle?.call();
            },
            // Step-by-step back: in fullscreen, the back button only exits
            // fullscreen and lands on the windowed player. A second back from
            // there exits the player to the previous (online/home) page.
            onBack: () => _setFullscreen(false),
            showShortcutHints:
                widget.playbackSettings?.showShortcutHints ?? true,
            showTrackControls: _isLocalVideo,
            audioTracks: _tracks.audio,
            subtitleTracks: _tracks.subtitle,
            currentAudioId: _activeTrack.audio.id,
            currentSubtitleId: _activeTrack.subtitle.id,
            onSelectAudio: _setAudioTrack,
            onSelectSubtitle: _setSubtitleTrack,
            subtitleOffsetMs: _subtitleOffsetMs,
            onSubtitleOffsetDelta: _nudgeSubtitleOffset,
            onSubtitleOffsetReset: _resetSubtitleOffset,
            onAddSubtitle: _loadExternalSubtitle,
            onSearchOnlineSubtitle: _isLocalVideo ? _loadOnlineSubtitle : null,
            showQualityControl: _isResolvableNetwork,
            currentMaxHeight: _maxHeight,
            onQualityChanged: _setQuality,
            onRetry: _retryLoad,
            onSkipNext: widget.onNext,
          ),
        ),
      );
    }

    return DesktopShell(
      selectedIndex: 0,
      onNavigate: widget.onNavigate,
      child: video == null
          ? const Center(
              child: EmptyStateView(
                title: 'No Video Loaded',
                subtitle: 'Select a file from the local library or open a URL.',
                icon: Icons.play_disabled_outlined,
              ),
            )
          : Focus(
              autofocus: true,
              onKeyEvent: _handleKey,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                padding: const EdgeInsets.all(32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back),
                          tooltip: 'Back to Home',
                          style: IconButton.styleFrom(
                            hoverColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
                          ),
                          onPressed: _exit,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            video.displayName,
                            style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _VideoArea(
                      video: video,
                      videoController: widget.videoController,
                      isPlaying: _isPlaying,
                      isLoading: _isLoading,
                      videoReady: _firstFrameReady,
                      loadingLabel: _loadingLabel,
                      loadError: _loadError,
                      positionListenable: _positionNotifier,
                      totalDuration: _duration,
                      duration: _durationLabel,
                      isFullscreen: false,
                      isPiP: _isPiP,
                      volume: _volume / 100,
                      isMuted: _isMuted,
                      brightness: _brightness,
                      playbackSpeed: _playbackSpeed,
                      aspectRatio: _aspectRatio,
                      zoom: _zoom,
                      onTogglePlay: _togglePlay,
                      onSeek: _seek,
                      onPrevious: widget.onPrevious,
                      onBackward: _seekBackward,
                      onForward: _seekForward,
                      onNext: widget.onNext,
                      onStop: _stop,
                      onVolumeChanged: (v) => _setVolume(v * 100),
                      onMuteToggle: _toggleMute,
                      onBrightnessChanged: _setBrightness,
                      onSpeedChanged: _setSpeed,
                      onAspectRatioChanged: _setAspectRatio,
                      onZoomChanged: _setZoom,
                      onFullscreenToggle: () => _setFullscreen(true),
                      onPiPToggle: widget.onPiPToggle ?? () {},
                      onBack: _exit,
                      showShortcutHints:
                          widget.playbackSettings?.showShortcutHints ?? true,
                      showTrackControls: _isLocalVideo,
                      audioTracks: _tracks.audio,
                      subtitleTracks: _tracks.subtitle,
                      currentAudioId: _activeTrack.audio.id,
                      currentSubtitleId: _activeTrack.subtitle.id,
                      onSelectAudio: _setAudioTrack,
                      onSelectSubtitle: _setSubtitleTrack,
                      subtitleOffsetMs: _subtitleOffsetMs,
                      onSubtitleOffsetDelta: _nudgeSubtitleOffset,
                      onSubtitleOffsetReset: _resetSubtitleOffset,
                      onAddSubtitle: _loadExternalSubtitle,
                      onSearchOnlineSubtitle: _isLocalVideo ? _loadOnlineSubtitle : null,
                      showQualityControl: _isResolvableNetwork,
                      currentMaxHeight: _maxHeight,
                      onQualityChanged: _setQuality,
                      onRetry: _retryLoad,
                      onSkipNext: widget.onNext,
                    ),
                    const SizedBox(height: 24),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final isWide = constraints.maxWidth > 900;
                        if (isWide) {
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 2,
                                child: _VideoInfoPanel(
                                  video: video,
                                  duration: _durationLabel,
                                ),
                              ),
                              const SizedBox(width: 20),
                              Expanded(
                                child: _ActionsPanel(
                                  video: video,
                                  isFavorite: widget.isFavorite,
                                  isWatchLater: widget.isWatchLater,
                                  onToggleFavorite: widget.onToggleFavorite,
                                  onToggleWatchLater: widget.onToggleWatchLater,
                                ),
                              ),
                            ],
                          );
                        }
                        return Column(
                          children: [
                            _VideoInfoPanel(
                              video: video,
                              duration: _durationLabel,
                            ),
                            const SizedBox(height: 20),
                            _ActionsPanel(
                              video: video,
                              isFavorite: widget.isFavorite,
                              isWatchLater: widget.isWatchLater,
                              onToggleFavorite: widget.onToggleFavorite,
                              onToggleWatchLater: widget.onToggleWatchLater,
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
                  ),
                  if (widget.playlistVideos != null)
                    _PlaylistSidebar(
                      title: widget.playlistTitle ?? 'Playlist',
                      videos: widget.playlistVideos!,
                      currentIndex: widget.currentPlaylistIndex ?? 0,
                      loading: widget.playlistLoading,
                      onTap: widget.onPlaylistVideoTap,
                      onRefresh: widget.onRefreshPlaylist,
                    ),
                ],
              ),
            ),
    );
  }
}

/// Right-side playlist panel shown during playlist playback (YouTube-style).
/// Lists every video in the active playlist with a thumbnail; the current one
/// is highlighted. Tapping a row jumps to that video.
class _PlaylistSidebar extends StatelessWidget {
  const _PlaylistSidebar({
    required this.title,
    required this.videos,
    required this.currentIndex,
    required this.onTap,
    this.loading = false,
    this.onRefresh,
  });

  final String title;
  final List<VideoItem> videos;
  final int currentIndex;
  final bool loading;
  final ValueChanged<int>? onTap;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: 320,
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          left: BorderSide(color: theme.dividerColor.withValues(alpha: 0.3)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${currentIndex + 1} / ${videos.length}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onRefresh != null)
                  IconButton(
                    icon: const Icon(Icons.refresh, size: 20),
                    tooltip: 'Refresh playlist',
                    onPressed: onRefresh,
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: theme.dividerColor.withValues(alpha: 0.3)),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 4),
              // One extra row at the end for the "loading more…" indicator.
              itemCount: videos.length + (loading ? 1 : 0),
              itemBuilder: (context, i) {
                if (i >= videos.length) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Center(
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  );
                }
                return _PlaylistSidebarTile(
                  video: videos[i],
                  index: i,
                  isCurrent: i == currentIndex,
                  onTap: onTap == null ? null : () => onTap!(i),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _PlaylistSidebarTile extends StatelessWidget {
  const _PlaylistSidebarTile({
    required this.video,
    required this.index,
    required this.isCurrent,
    required this.onTap,
  });

  final VideoItem video;
  final int index;
  final bool isCurrent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final thumb = video.thumbnailPath;
    return Material(
      color: isCurrent
          ? kPrimaryColor.withValues(alpha: 0.14)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Now-playing marker / index.
              SizedBox(
                width: 18,
                child: isCurrent
                    ? Icon(Icons.play_arrow, size: 16, color: kPrimaryColor)
                    : Text(
                        '${index + 1}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
              ),
              const SizedBox(width: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 100,
                  height: 56,
                  child: ThumbnailImage(
                    thumbnailPath: thumb,
                    fallbackIcon: Icons.movie_outlined,
                    iconSize: 20,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  video.displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                    color: isCurrent ? kPrimaryColor : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VideoArea extends StatefulWidget {
  const _VideoArea({
    required this.video,
    required this.videoController,
    required this.isPlaying,
    required this.isLoading,
    required this.videoReady,
    required this.loadingLabel,
    required this.loadError,
    required this.positionListenable,
    required this.totalDuration,
    required this.duration,
    required this.isFullscreen,
    required this.isPiP,
    required this.volume,
    required this.isMuted,
    required this.brightness,
    required this.playbackSpeed,
    required this.aspectRatio,
    required this.zoom,
    required this.onTogglePlay,
    required this.onSeek,
    required this.onPrevious,
    required this.onBackward,
    required this.onForward,
    required this.onNext,
    required this.onStop,
    required this.onVolumeChanged,
    required this.onMuteToggle,
    required this.onBrightnessChanged,
    required this.onSpeedChanged,
    required this.onAspectRatioChanged,
    required this.onZoomChanged,
    required this.onFullscreenToggle,
    required this.onPiPToggle,
    required this.onBack,
    this.showShortcutHints = true,
    this.showTrackControls = false,
    this.audioTracks = const [],
    this.subtitleTracks = const [],
    this.currentAudioId = '',
    this.currentSubtitleId = '',
    this.onSelectAudio,
    this.onSelectSubtitle,
    this.subtitleOffsetMs = 0,
    this.onSubtitleOffsetDelta,
    this.onSubtitleOffsetReset,
    this.onAddSubtitle,
    this.onSearchOnlineSubtitle,
    this.showQualityControl = false,
    this.currentMaxHeight = 0,
    this.onQualityChanged,
    this.onRetry,
    this.onSkipNext,
  });

  final VideoItem video;
  final VideoController videoController;
  final bool isPlaying;
  final bool isLoading;
  final bool videoReady;
  final String? loadingLabel;
  final String? loadError;
  /// Live playback position, listened to by only the seek-bar row so a tick
  /// repaints a handful of widgets instead of the whole player (Task 1 perf).
  final ValueListenable<Duration> positionListenable;

  /// Total media duration, used to compute the seek fraction. Changes rarely.
  final Duration totalDuration;
  final String duration;
  final bool isFullscreen;
  final bool isPiP;
  final double volume;
  final bool isMuted;
  final double brightness;
  final double playbackSpeed;
  final String aspectRatio;
  final double zoom;
  final VoidCallback onTogglePlay;
  final ValueChanged<double> onSeek;
  final VoidCallback? onPrevious;
  final VoidCallback onBackward;
  final VoidCallback onForward;
  final VoidCallback? onNext;
  final VoidCallback onStop;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onMuteToggle;
  final ValueChanged<double> onBrightnessChanged;
  final ValueChanged<double> onSpeedChanged;
  final ValueChanged<String> onAspectRatioChanged;
  final ValueChanged<double> onZoomChanged;
  final VoidCallback onFullscreenToggle;
  final VoidCallback onPiPToggle;
  final VoidCallback onBack;

  /// When true, control tooltips append their keyboard shortcut (e.g. "(Space)").
  final bool showShortcutHints;

  /// Subtitle/audio track controls — shown only for local videos.
  final bool showTrackControls;
  final List<AudioTrack> audioTracks;
  final List<SubtitleTrack> subtitleTracks;
  final String currentAudioId;
  final String currentSubtitleId;
  final ValueChanged<AudioTrack>? onSelectAudio;
  final ValueChanged<SubtitleTrack>? onSelectSubtitle;

  /// Subtitle timing offset in milliseconds (+ delays, − advances) and the
  /// callbacks that nudge / reset it (Task 14).
  final int subtitleOffsetMs;
  final ValueChanged<int>? onSubtitleOffsetDelta;
  final VoidCallback? onSubtitleOffsetReset;
  final VoidCallback? onAddSubtitle;
  final VoidCallback? onSearchOnlineSubtitle;

  /// Video-quality menu — shown only for resolvable network/URL videos.
  /// [currentMaxHeight] is the selected cap (0 = Auto); [onQualityChanged] is
  /// called with the new max height.
  final bool showQualityControl;
  final int currentMaxHeight;
  final ValueChanged<int>? onQualityChanged;

  /// Recovery actions shown on the load-error overlay. [onSkipNext] is null at
  /// the end of the queue (button hidden).
  final VoidCallback? onRetry;
  final VoidCallback? onSkipNext;

  @override
  State<_VideoArea> createState() => _VideoAreaState();
}

class _VideoAreaState extends State<_VideoArea> {
  bool _hovered = false;
  Timer? _hideTimer;

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  void _startHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && widget.isPlaying) {
        setState(() => _hovered = false);
      }
    });
  }

  void _onMouseMove() {
    if (!_hovered) {
      setState(() => _hovered = true);
    }
    _startHideTimer();
  }

  /// Tooltip text with the keyboard shortcut appended when the "learning hover"
  /// setting is on, e.g. `_hint('Play', 'Space')` → "Play (Space)" / "Play".
  String _hint(String label, [String? key]) =>
      (widget.showShortcutHints && key != null) ? '$label ($key)' : label;

  /// Controls are shown while hovering, or whenever the video isn't actively
  /// playing (paused / loading / errored), so the user always has access.
  bool get _controlsVisible =>
      _hovered ||
      !widget.isPlaying ||
      widget.isLoading ||
      widget.loadError != null;

  @override
  Widget build(BuildContext context) {
    // In fullscreen, hide the cursor along with the controls for an immersive
    // viewing experience; it reappears the moment the mouse moves.
    final cursor = widget.isFullscreen && !_controlsVisible
        ? SystemMouseCursors.none
        : MouseCursor.defer;

    return MouseRegion(
      cursor: cursor,
      onEnter: (_) => _onMouseMove(),
      onHover: (_) => _onMouseMove(),
      onExit: (_) {
        _hideTimer?.cancel();
        setState(() => _hovered = false);
      },
      child: GestureDetector(
        onTap: widget.onTogglePlay,
        // Double-tap toggles fullscreen (and back). onFullscreenToggle is wired
        // per-view: windowed → enter fullscreen, fullscreen → exit, so a
        // double-tap works both ways.
        onDoubleTap: widget.onFullscreenToggle,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 300),
          decoration: BoxDecoration(
            color: Colors.black,
            borderRadius: BorderRadius.circular(widget.isFullscreen ? 0 : 16),
            boxShadow: [
              if (!widget.isFullscreen)
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.3),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Opaque black base — guarantees there is never a transparent
                // gap behind the video surface during a switch.
                const ColoredBox(color: Colors.black),
                // Keep the shared video surface mounted (stable controller), but
                // paint an opaque black cover OVER it until the new video's
                // frames are actually flowing. Unmounting/remounting the surface
                // let mpv's retained texture flash the previous frame for one
                // frame on remount; covering it on top eliminates that flash on
                // both the Continue-Watching and PiP-restore paths (Task 7).
                ColorFiltered(
                  colorFilter: ColorFilter.matrix([
                    widget.brightness, 0, 0, 0, 0,
                    0, widget.brightness, 0, 0, 0,
                    0, 0, widget.brightness, 0, 0,
                    0, 0, 0, 1, 0,
                  ]),
                  child: Video(
                    controller: widget.videoController,
                    fill: Colors.black,
                    controls: NoVideoControls,
                  ),
                ),
                // Cover the surface until the first frame of THIS video is ready
                // (or while loading / on error) so no stale frame shows through.
                if (!widget.videoReady ||
                    widget.isLoading ||
                    widget.loadError != null)
                  const ColoredBox(color: Colors.black),
                if (widget.isLoading)
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(color: Colors.white),
                        if (widget.loadingLabel != null) ...[
                          const SizedBox(height: 14),
                          Text(
                            widget.loadingLabel!,
                            style: const TextStyle(color: Colors.white70, fontSize: 13),
                          ),
                        ],
                      ],
                    ),
                  ),
                if (widget.loadError != null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.error_outline,
                            color: Colors.white70,
                            size: 48,
                          ),
                          const SizedBox(height: 16),
                          Builder(builder: (context) {
                            // A blank line separates the friendly text from the
                            // raw technical detail (FriendlyError.overlayText).
                            // The detail draws in the smallest tier: present for
                            // bug reports, but it never shouts at the user.
                            final blocks = widget.loadError!.split('\n\n');
                            final parts = blocks.first.split('\n');
                            return Column(
                              children: [
                                Text(
                                  parts.first,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (parts.length > 1) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    parts.skip(1).join('\n'),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                        color: Colors.white54, fontSize: 13),
                                  ),
                                ],
                                if (blocks.length > 1) ...[
                                  const SizedBox(height: 10),
                                  Text(
                                    blocks.skip(1).join('\n\n'),
                                    textAlign: TextAlign.center,
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        color: Colors.white38, fontSize: 11),
                                  ),
                                ],
                              ],
                            );
                          }),
                          if (widget.onRetry != null ||
                              widget.onSkipNext != null) ...[
                            const SizedBox(height: 20),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (widget.onRetry != null)
                                  FilledButton.icon(
                                    onPressed: widget.onRetry,
                                    icon: const Icon(Icons.refresh, size: 18),
                                    label: const Text('Retry'),
                                  ),
                                if (widget.onRetry != null &&
                                    widget.onSkipNext != null)
                                  const SizedBox(width: 12),
                                if (widget.onSkipNext != null)
                                  OutlinedButton.icon(
                                    onPressed: widget.onSkipNext,
                                    icon: const Icon(Icons.skip_next, size: 18),
                                    label: const Text('Skip to next'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.white,
                                      side: const BorderSide(
                                          color: Colors.white38),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                if (!widget.isPlaying &&
                    !widget.isLoading &&
                    widget.loadError == null)
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.5),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.play_arrow,
                        color: Colors.white,
                        size: 56,
                      ),
                    ),
                  ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    ignoring: !_controlsVisible,
                    child: AnimatedOpacity(
                      opacity: _controlsVisible ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeOut,
                      child: GestureDetector(
                      onTap: () {},
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.8),
                            Colors.black.withValues(alpha: 0.3),
                            Colors.transparent,
                          ],
                        ),
                      ),
                      child: Row(
                        children: [
                          ClipOval(
                            child: Material(
                              color: Colors.black54,
                              child: IconButton(
                                icon: const Icon(Icons.arrow_back, color: Colors.white, size: 20),
                                tooltip: 'Back to Home',
                                onPressed: widget.onBack,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          SourceBadge(sourceType: widget.video.sourceType),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              widget.video.displayName,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 12),
                          ClipOval(
                            child: Material(
                              color: Colors.black54,
                              child: IconButton(
                                icon: const Icon(Icons.close, color: Colors.white, size: 20),
                                tooltip: 'Close Video',
                                onPressed: widget.onBack,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    ),
                    ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    ignoring: !_controlsVisible,
                    child: AnimatedOpacity(
                      opacity: _controlsVisible ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeOut,
                      child: GestureDetector(
                      onTap: () {},
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [
                              Colors.black.withValues(alpha: 0.85),
                              Colors.black.withValues(alpha: 0.4),
                              Colors.transparent,
                            ],
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Only this row listens to the live position, so a
                            // per-tick update repaints the seek bar + time label
                            // instead of the entire PlayerScreen (Task 1 perf).
                            ValueListenableBuilder<Duration>(
                              valueListenable: widget.positionListenable,
                              builder: (context, pos, _) {
                                final totalMs =
                                    widget.totalDuration.inMilliseconds;
                                final fraction = totalMs <= 0
                                    ? 0.0
                                    : (pos.inMilliseconds / totalMs)
                                        .clamp(0.0, 1.0);
                                return Row(
                                  children: [
                                    Text(
                                      formatClock(pos),
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    Expanded(
                                      child: SliderTheme(
                                        data: SliderTheme.of(context).copyWith(
                                          trackHeight: 4,
                                          activeTrackColor: kPrimaryColor,
                                          inactiveTrackColor: Colors.white30,
                                          thumbColor: kPrimaryColor,
                                          thumbShape:
                                              const RoundSliderThumbShape(
                                            enabledThumbRadius: 6,
                                          ),
                                          overlayShape:
                                              const RoundSliderOverlayShape(
                                            overlayRadius: 12,
                                          ),
                                        ),
                                        child: Slider(
                                          value: fraction,
                                          onChanged: widget.onSeek,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      widget.duration,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                _OverlayButton(
                                  icon: widget.isPlaying
                                      ? Icons.pause
                                      : Icons.play_arrow,
                                  tooltip: _hint(
                                      widget.isPlaying ? 'Pause' : 'Play',
                                      'Space'),
                                  onPressed: widget.onTogglePlay,
                                ),
                                _OverlayButton(
                                  icon: Icons.skip_previous,
                                  tooltip: _hint('Previous', 'Ctrl+←'),
                                  onPressed: widget.onPrevious,
                                ),
                                _OverlayButton(
                                  icon: Icons.replay_10,
                                  tooltip: _hint('Backward 10 Seconds', '←'),
                                  onPressed: widget.onBackward,
                                ),
                                _OverlayButton(
                                  icon: Icons.forward_10,
                                  tooltip: _hint('Forward 10 Seconds', '→'),
                                  onPressed: widget.onForward,
                                ),
                                _OverlayButton(
                                  icon: Icons.skip_next,
                                  tooltip: _hint('Next', 'Ctrl+→'),
                                  onPressed: widget.onNext,
                                ),
                                const SizedBox(width: 8),
                                _OverlayVolumeControl(
                                  volume: widget.volume,
                                  isMuted: widget.isMuted,
                                  muteTooltip: _hint('Mute', 'M'),
                                  onVolumeChanged: widget.onVolumeChanged,
                                  onMuteToggle: widget.onMuteToggle,
                                ),
                                const Spacer(),
                                _OverlaySliderControl(
                                  icon: Icons.brightness_6_outlined,
                                  tooltip: 'Brightness',
                                  value: widget.brightness,
                                  onChanged: widget.onBrightnessChanged,
                                ),
                                const SizedBox(width: 8),
                                _OverlaySpeedSelector(
                                  speed: widget.playbackSpeed,
                                  onChanged: widget.onSpeedChanged,
                                  showShortcutHints: widget.showShortcutHints,
                                ),
                                const SizedBox(width: 8),
                                _OverlayAspectRatioSelector(
                                  current: widget.aspectRatio,
                                  onChanged: widget.onAspectRatioChanged,
                                ),
                                const SizedBox(width: 8),
                                _OverlayZoomSelector(
                                  zoom: widget.zoom,
                                  onChanged: widget.onZoomChanged,
                                ),
                                // Subtitle + audio track menus, local videos only.
                                if (widget.showTrackControls) ...[
                                  const SizedBox(width: 8),
                                  _OverlaySubtitleSelector(
                                    tracks: widget.subtitleTracks,
                                    currentId: widget.currentSubtitleId,
                                    onSelected: widget.onSelectSubtitle,
                                    onAddFile: widget.onAddSubtitle,
                                    onSearchOnline: widget.onSearchOnlineSubtitle,
                                    offsetMs: widget.subtitleOffsetMs,
                                    onOffsetDelta: widget.onSubtitleOffsetDelta,
                                    onOffsetReset: widget.onSubtitleOffsetReset,
                                  ),
                                  const SizedBox(width: 8),
                                  _OverlayAudioSelector(
                                    tracks: widget.audioTracks,
                                    currentId: widget.currentAudioId,
                                    onSelected: widget.onSelectAudio,
                                  ),
                                ],
                                // Quality menu, network/URL videos only.
                                if (widget.showQualityControl) ...[
                                  const SizedBox(width: 8),
                                  _OverlayQualitySelector(
                                    currentMaxHeight: widget.currentMaxHeight,
                                    onSelected: widget.onQualityChanged,
                                  ),
                                ],
                                const SizedBox(width: 8),
                                _OverlayButton(
                                  icon: Icons.picture_in_picture_alt_outlined,
                                  tooltip: 'Picture-in-Picture',
                                  onPressed: widget.onPiPToggle,
                                  isActive: widget.isPiP,
                                ),
                                _OverlayButton(
                                  icon: widget.isFullscreen
                                      ? Icons.fullscreen_exit
                                      : Icons.fullscreen,
                                  tooltip: _hint('Fullscreen', 'F'),
                                  onPressed: widget.onFullscreenToggle,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OverlayButton extends StatefulWidget {
  const _OverlayButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.isActive = false,
  });

  final IconData icon;
  final String tooltip;
  /// When null, the button is shown disabled (dimmed and non-interactive) —
  /// used for Next/Previous at the queue boundaries.
  final VoidCallback? onPressed;
  final bool isActive;

  @override
  State<_OverlayButton> createState() => _OverlayButtonState();
}

class _OverlayButtonState extends State<_OverlayButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final disabled = widget.onPressed == null;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Tooltip(
        message: widget.tooltip,
        child: IconButton(
          onPressed: widget.onPressed,
          icon: Icon(widget.icon, size: 20),
          style: IconButton.styleFrom(
            foregroundColor: widget.isActive ? kPrimaryColor : Colors.white,
            disabledForegroundColor: Colors.white.withValues(alpha: 0.28),
            backgroundColor: (_hovered && !disabled)
                ? Colors.white.withValues(alpha: 0.15)
                : Colors.transparent,
          ),
        ),
      ),
    );
  }
}

class _OverlayVolumeControl extends StatefulWidget {
  const _OverlayVolumeControl({
    required this.volume,
    required this.isMuted,
    required this.onVolumeChanged,
    required this.onMuteToggle,
    this.muteTooltip = 'Mute',
  });

  final double volume;
  final bool isMuted;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onMuteToggle;
  final String muteTooltip;

  @override
  State<_OverlayVolumeControl> createState() => _OverlayVolumeControlState();
}

class _OverlayVolumeControlState extends State<_OverlayVolumeControl> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _OverlayButton(
            icon: widget.isMuted
                ? Icons.volume_off
                : widget.volume > 1.0
                    ? Icons.volume_up
                    : Icons.volume_down,
            tooltip: widget.muteTooltip,
            onPressed: widget.onMuteToggle,
          ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: _hovered ? 130 : 0,
            curve: Curves.easeInOut,
            decoration: const BoxDecoration(),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: 130,
              child: Row(
                children: [
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        // Above 100% the track turns amber to signal boost.
                        activeTrackColor: widget.volume > 1.0
                            ? const Color(0xFFFFA726)
                            : Colors.white,
                        inactiveTrackColor: Colors.white30,
                        thumbColor: widget.volume > 1.0
                            ? const Color(0xFFFFA726)
                            : Colors.white,
                        thumbShape:
                            const RoundSliderThumbShape(enabledThumbRadius: 4),
                        overlayShape:
                            const RoundSliderOverlayShape(overlayRadius: 8),
                      ),
                      child: Slider(
                        value: (widget.isMuted ? 0.0 : widget.volume)
                            .clamp(0.0, 2.0),
                        max: 2.0,
                        onChanged: widget.onVolumeChanged,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 38,
                    child: Text(
                      '${((widget.isMuted ? 0 : widget.volume) * 100).round()}%',
                      style: TextStyle(
                        color: widget.volume > 1.0
                            ? const Color(0xFFFFA726)
                            : Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OverlaySliderControl extends StatefulWidget {
  const _OverlaySliderControl({
    required this.icon,
    required this.tooltip,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String tooltip;
  final double value;
  final ValueChanged<double> onChanged;

  @override
  State<_OverlaySliderControl> createState() => _OverlaySliderControlState();
}

class _OverlaySliderControlState extends State<_OverlaySliderControl> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: widget.tooltip,
            child: Icon(widget.icon, color: Colors.white, size: 20),
          ),
          const SizedBox(width: 4),
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: _hovered ? 80 : 0,
            curve: Curves.easeInOut,
            decoration: const BoxDecoration(),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: 80,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  activeTrackColor: Colors.white,
                  inactiveTrackColor: Colors.white30,
                  thumbColor: Colors.white,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 8),
                ),
                child: Slider(
                  value: widget.value,
                  onChanged: widget.onChanged,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OverlaySpeedSelector extends StatelessWidget {
  const _OverlaySpeedSelector({
    required this.speed,
    required this.onChanged,
    this.showShortcutHints = true,
  });

  final double speed;
  final ValueChanged<double> onChanged;
  final bool showShortcutHints;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<double>(
      tooltip: showShortcutHints
          ? 'Playback speed  (use < and > keys)'
          : 'Playback speed',
      initialValue: speed,
      onSelected: onChanged,
      color: Colors.grey[900],
      itemBuilder: (context) => kSpeedSteps.map((s) {
        final isSelected = (s - speed).abs() < 0.001;
        return PopupMenuItem(
          value: s,
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: isSelected
                    ? const Icon(Icons.check, color: kPrimaryColor, size: 18)
                    : null,
              ),
              Text(
                speedLabelMenu(s),
                style: TextStyle(
                  color: isSelected ? kPrimaryColor : Colors.white,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
            ],
          ),
        );
      }).toList(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.white54),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.speed, color: Colors.white, size: 14),
            const SizedBox(width: 4),
            Text(
              speedLabelShort(speed),
              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
    );
  }
}

/// VLC-style aspect-ratio menu in the player overlay.
class _OverlayAspectRatioSelector extends StatelessWidget {
  const _OverlayAspectRatioSelector({
    required this.current,
    required this.onChanged,
  });

  final String current;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: 'Aspect ratio',
      initialValue: current,
      onSelected: onChanged,
      color: Colors.grey[900],
      itemBuilder: (context) => kAspectRatios.keys.map((name) {
        final isSelected = name == current;
        return PopupMenuItem(
          value: name,
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: isSelected
                    ? const Icon(Icons.check, color: kPrimaryColor, size: 18)
                    : null,
              ),
              Text(
                name,
                style: TextStyle(
                  color: isSelected ? kPrimaryColor : Colors.white,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
            ],
          ),
        );
      }).toList(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.white54),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.aspect_ratio, color: Colors.white, size: 14),
            const SizedBox(width: 4),
            Text(
              current == 'Default' ? 'Auto' : current,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// VLC-style zoom menu in the player overlay.
class _OverlayZoomSelector extends StatelessWidget {
  const _OverlayZoomSelector({
    required this.zoom,
    required this.onChanged,
  });

  final double zoom;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<double>(
      tooltip: 'Zoom',
      initialValue: zoom,
      onSelected: onChanged,
      color: Colors.grey[900],
      itemBuilder: (context) => kZoomLevels.map((z) {
        final isSelected = (z - zoom).abs() < 0.001;
        return PopupMenuItem(
          value: z,
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: isSelected
                    ? const Icon(Icons.check, color: kPrimaryColor, size: 18)
                    : null,
              ),
              Text(
                zoomLabel(z),
                style: TextStyle(
                  color: isSelected ? kPrimaryColor : Colors.white,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
            ],
          ),
        );
      }).toList(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.white54),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.zoom_in, color: Colors.white, size: 14),
            const SizedBox(width: 4),
            Text(
              zoomLabel(zoom),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Friendly label for an audio/subtitle track: title and/or language, with the
/// special mpv `auto`/`no` ids shown as "Auto"/"Off".
String _trackLabel(String id, String? title, String? language) {
  if (id == 'auto') return 'Auto';
  if (id == 'no') return 'Off';
  final parts = <String>[
    if (title != null && title.isNotEmpty) title,
    if (language != null && language.isNotEmpty) language,
  ];
  return parts.isEmpty ? 'Track $id' : parts.join(' · ');
}

/// Subtitle track menu (local videos). Lists embedded tracks only.
class _OverlaySubtitleSelector extends StatelessWidget {
  const _OverlaySubtitleSelector({
    required this.tracks,
    required this.currentId,
    required this.onSelected,
    this.onAddFile,
    this.onSearchOnline,
    this.offsetMs = 0,
    this.onOffsetDelta,
    this.onOffsetReset,
  });

  final List<SubtitleTrack> tracks;
  final String currentId;
  final ValueChanged<SubtitleTrack>? onSelected;
  final VoidCallback? onAddFile;
  final VoidCallback? onSearchOnline;
  final int offsetMs;
  final ValueChanged<int>? onOffsetDelta;
  final VoidCallback? onOffsetReset;

  static String _offsetLabel(int ms) {
    final secs = ms / 1000;
    final sign = ms > 0 ? '+' : '';
    return '$sign${secs.toStringAsFixed(1)}s';
  }

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<Object>(
      tooltip: 'Subtitles',
      color: Colors.grey[900],
      onSelected: (value) {
        if (value is SubtitleTrack) {
          onSelected?.call(value);
        } else if (value == 'load_external') {
          onAddFile?.call();
        } else if (value == 'search_online') {
          onSearchOnline?.call();
        }
      },
      itemBuilder: (context) => [
        for (final t in tracks)
          PopupMenuItem<Object>(
            value: t,
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  child: t.id == currentId
                      ? const Icon(Icons.check, color: kPrimaryColor, size: 18)
                      : null,
                ),
                Flexible(
                  child: Text(
                    _trackLabel(t.id, t.title, t.language),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: t.id == currentId ? kPrimaryColor : Colors.white,
                      fontWeight:
                          t.id == currentId ? FontWeight.w700 : FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (tracks.isNotEmpty) const PopupMenuDivider(),
        const PopupMenuItem<Object>(
          value: 'load_external',
          child: Row(
            children: [
              Icon(Icons.upload_file_outlined, color: Colors.white, size: 18),
              SizedBox(width: 12),
              Text('Load External Subtitle',
                  style: TextStyle(color: Colors.white)),
            ],
          ),
        ),
        if (onSearchOnline != null)
          const PopupMenuItem<Object>(
            value: 'search_online',
            child: Row(
              children: [
                Icon(Icons.public, color: Colors.white, size: 18),
                SizedBox(width: 12),
                Text('Search Online Subtitles',
                    style: TextStyle(color: Colors.white)),
              ],
            ),
          ),
        // Subtitle timing controls (Task 14). Disabled item so the buttons can
        // be tapped repeatedly without closing the menu.
        if (onOffsetDelta != null) ...[
          const PopupMenuDivider(),
          PopupMenuItem<Object>(
            enabled: false,
            child: Row(
              children: [
                const Text('Timing',
                    style: TextStyle(color: Colors.white70, fontSize: 12)),
                const Spacer(),
                IconButton(
                  tooltip: 'Subtitles earlier',
                  icon: const Icon(Icons.remove, color: Colors.white, size: 18),
                  onPressed: () => onOffsetDelta?.call(-500),
                ),
                SizedBox(
                  width: 52,
                  child: Text(
                    _offsetLabel(offsetMs),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  tooltip: 'Subtitles later',
                  icon: const Icon(Icons.add, color: Colors.white, size: 18),
                  onPressed: () => onOffsetDelta?.call(500),
                ),
                IconButton(
                  tooltip: 'Reset timing',
                  icon: const Icon(Icons.restore, color: Colors.white, size: 18),
                  onPressed: () => onOffsetReset?.call(),
                ),
              ],
            ),
          ),
        ],
      ],
      child: const Icon(Icons.subtitles_outlined, color: Colors.white, size: 20),
    );
  }
}

/// Audio track menu (local videos) — switches between embedded audio streams.
class _OverlayAudioSelector extends StatelessWidget {
  const _OverlayAudioSelector({
    required this.tracks,
    required this.currentId,
    required this.onSelected,
  });

  final List<AudioTrack> tracks;
  final String currentId;
  final ValueChanged<AudioTrack>? onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<AudioTrack>(
      tooltip: 'Audio track',
      color: Colors.grey[900],
      onSelected: (t) => onSelected?.call(t),
      itemBuilder: (context) => [
        for (final t in tracks)
          PopupMenuItem<AudioTrack>(
            value: t,
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  child: t.id == currentId
                      ? const Icon(Icons.check, color: kPrimaryColor, size: 18)
                      : null,
                ),
                Flexible(
                  child: Text(
                    _trackLabel(t.id, t.title, t.language),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: t.id == currentId ? kPrimaryColor : Colors.white,
                      fontWeight:
                          t.id == currentId ? FontWeight.w700 : FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
      child: const Icon(Icons.audiotrack_outlined, color: Colors.white, size: 20),
    );
  }
}

/// Video-quality menu (network/URL videos). Lets the user cap the stream
/// resolution (Auto / 1080p / 720p / …); picking one re-resolves the stream at
/// that quality and resumes in place. Shows the current choice as a chip.
class _OverlayQualitySelector extends StatelessWidget {
  const _OverlayQualitySelector({
    required this.currentMaxHeight,
    required this.onSelected,
  });

  final int currentMaxHeight;
  final ValueChanged<int>? onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<int>(
      tooltip: 'Quality',
      color: Colors.grey[900],
      onSelected: (h) => onSelected?.call(h),
      itemBuilder: (context) => [
        for (final h in YtDlpService.qualitySteps)
          PopupMenuItem<int>(
            value: h,
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  child: h == currentMaxHeight
                      ? const Icon(Icons.check, color: kPrimaryColor, size: 18)
                      : null,
                ),
                Text(
                  YtDlpService.qualityLabel(h),
                  style: TextStyle(
                    color: h == currentMaxHeight ? kPrimaryColor : Colors.white,
                    fontWeight:
                        h == currentMaxHeight ? FontWeight.w700 : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.white54),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.high_quality_outlined, color: Colors.white, size: 14),
            const SizedBox(width: 4),
            Text(
              YtDlpService.qualityLabel(currentMaxHeight),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VideoInfoPanel extends StatelessWidget {
  const _VideoInfoPanel({
    required this.video,
    required this.duration,
  });

  final VideoItem video;
  final String duration;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Resolution / file size / format are filesystem facts that only make sense
    // for local files; URL videos stream from a CDN and these read "Unknown" or
    // are misleading, so hide them for network sources (Task 4).
    final isLocal = video.sourceType == VideoSourceType.local;
    // For network videos, show displayName (the friendly title). For local files,
    // show the filename with extension, falling back to displayName if needed.
    final titleValue = isLocal ? (video.fileName ?? video.displayName) : video.displayName;

    return DesktopCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Video Information',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 20),
          _InfoRow(
            label: 'File Name',
            value: titleValue,
          ),
          if (video.filePath != null)
            _InfoRow(label: 'File Path', value: video.filePath!),
          if (isLocal)
            _InfoRow(label: 'Resolution', value: video.resolution ?? 'Unknown'),
          _InfoRow(label: 'Duration', value: duration),
          if (isLocal)
            _InfoRow(label: 'File Size', value: video.fileSize ?? 'Unknown'),
          if (isLocal)
            _InfoRow(label: 'Video Format', value: video.format ?? 'Unknown'),
          _InfoRow(label: 'Source Type', value: video.sourceType.label),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionsPanel extends StatelessWidget {
  const _ActionsPanel({
    required this.video,
    this.isFavorite = false,
    this.isWatchLater = false,
    this.onToggleFavorite,
    this.onToggleWatchLater,
  });

  final VideoItem video;
  final bool isFavorite;
  final bool isWatchLater;
  final VoidCallback? onToggleFavorite;
  final VoidCallback? onToggleWatchLater;

  void _openFileLocation(BuildContext context) {
    final path = video.filePath;
    if (path == null) return;

    try {
      if (Platform.isWindows) {
        Process.run('explorer.exe', ['/select,', path]);
      } else if (Platform.isMacOS) {
        Process.run('open', ['-R', path]);
      } else {
        // Linux â€” open the containing directory
        final sep = path.contains('/') ? '/' : '\\';
        final dir = path.substring(0, path.lastIndexOf(sep));
        Process.run('xdg-open', [dir]);
      }
    } catch (e) {
      showAppSnackBar(context, 'Could not open file location: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return DesktopCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Actions',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _ActionButton(
                icon: isFavorite ? Icons.favorite : Icons.favorite_outline,
                label: isFavorite ? 'Remove Favorite' : 'Favorite',
                onPressed: () {
                  onToggleFavorite?.call();
                  showAppSnackBar(
                    context,
                    isFavorite ? 'Removed from favorites' : 'Added to favorites',
                  );
                },
              ),
              _ActionButton(
                icon: isWatchLater
                    ? Icons.watch_later
                    : Icons.watch_later_outlined,
                label: isWatchLater ? 'Remove Watch Later' : 'Watch Later',
                onPressed: () {
                  onToggleWatchLater?.call();
                  showAppSnackBar(
                    context,
                    isWatchLater
                        ? 'Removed from Watch Later'
                        : 'Added to Watch Later',
                  );
                },
              ),
              if (video.filePath != null &&
                  !video.filePath!.startsWith('http'))
                _ActionButton(
                  icon: Icons.playlist_add,
                  label: 'Add to Playlist',
                  onPressed: () => showAddToPlaylistDialog(
                    context,
                    sourceKey: video.filePath!,
                    title: video.displayName,
                    thumbnail: video.thumbnailPath,
                  ),
                ),
              if (video.filePath != null &&
                  !video.filePath!.startsWith('http'))
                _ActionButton(
                  icon: Icons.folder_open_outlined,
                  label: 'Open File Location',
                  onPressed: () => _openFileLocation(context),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ActionButton extends StatefulWidget {
  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  State<_ActionButton> createState() => _ActionButtonState();
}

class _ActionButtonState extends State<_ActionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered ? 1.03 : 1.0,
        duration: const Duration(milliseconds: 150),
        child: OutlinedButton.icon(
          onPressed: widget.onPressed,
          icon: Icon(widget.icon, size: 18),
          label: Text(widget.label),
          style: OutlinedButton.styleFrom(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Online subtitle search ──────────────────────────────────────────────────

/// Searches OpenSubtitles by title and downloads the chosen subtitle to a
/// permanently-cached local file, returning its path. Pops null on cancel.
/// See [OpenSubtitlesService] for the actual search/download/cache logic.
class _OnlineSubtitleSearchDialog extends StatefulWidget {
  const _OnlineSubtitleSearchDialog({required this.initialQuery});
  final String initialQuery;

  @override
  State<_OnlineSubtitleSearchDialog> createState() =>
      _OnlineSubtitleSearchDialogState();
}

class _OnlineSubtitleSearchDialogState
    extends State<_OnlineSubtitleSearchDialog> {
  late final TextEditingController _ctrl;
  String _langFilter = 'all';
  List<SubtitleResult> _results = [];
  bool _searching = false;
  String? _searchError;
  String? _downloading; // fileId of subtitle being downloaded

  static const _languages = <String, String>{
    'all': 'All Languages',
    'eng': 'English',
    'hin': 'Hindi',
    'tam': 'Tamil',
    'tel': 'Telugu',
    'mal': 'Malayalam',
    'kan': 'Kannada',
    'fra': 'French',
    'deu': 'German',
    'spa': 'Spanish',
    'por': 'Portuguese',
    'ita': 'Italian',
    'jpn': 'Japanese',
    'kor': 'Korean',
    'zho': 'Chinese',
    'ara': 'Arabic',
    'rus': 'Russian',
  };

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialQuery);
    if (widget.initialQuery.isNotEmpty) _search();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final q = _ctrl.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _searching = true;
      _searchError = null;
      _results = [];
    });
    try {
      final results = await OpenSubtitlesService.instance
          .search(q, langCode: _langFilter == 'all' ? null : _langFilter);
      if (!mounted) return;
      setState(() {
        _results = results;
        _searching = false;
        if (results.isEmpty) _searchError = 'No subtitles found. Try a shorter title.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _searchError = 'Search failed — check your connection.';
      });
    }
  }

  Future<void> _pick(SubtitleResult sub) async {
    setState(() => _downloading = sub.fileId);
    try {
      final path = await OpenSubtitlesService.instance.download(sub);
      if (!mounted) return;
      if (path != null) {
        Navigator.of(context).pop(path);
      } else {
        setState(() {
          _downloading = null;
          _searchError = 'Download failed. Try another result.';
        });
      }
    } on SubtitleDownloadException catch (e) {
      if (mounted) {
        setState(() {
          _downloading = null;
          _searchError = e.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _downloading = null;
          _searchError = 'Download failed: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.grey[900],
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 580),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Header ──────────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  const Icon(Icons.public, color: kPrimaryColor, size: 18),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text('Search Online Subtitles',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600)),
                  ),
                  IconButton(
                    icon:
                        const Icon(Icons.close, color: Colors.white54, size: 18),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(color: Colors.white12, height: 1),
            // ── Search bar + language ────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'Movie or episode title…',
                        hintStyle: const TextStyle(color: Colors.white38),
                        filled: true,
                        fillColor: Colors.white10,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.search,
                              color: Colors.white54, size: 18),
                          onPressed: _search,
                        ),
                      ),
                      onSubmitted: (_) => _search(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  DropdownButton<String>(
                    value: _langFilter,
                    dropdownColor: Colors.grey[850],
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                    underline: const SizedBox(),
                    items: _languages.entries
                        .map((e) => DropdownMenuItem(
                            value: e.key,
                            child: Text(e.value,
                                style: const TextStyle(fontSize: 12))))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setState(() => _langFilter = v);
                    },
                  ),
                ],
              ),
            ),
            // ── Results ──────────────────────────────────────────────────────
            if (_searching)
              const Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(color: kPrimaryColor),
              )
            else if (_searchError != null)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text(_searchError!,
                    style:
                        const TextStyle(color: Colors.white54, fontSize: 13)),
              )
            else if (_results.isNotEmpty)
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _results.length,
                  separatorBuilder: (_, __) =>
                      const Divider(color: Colors.white10, height: 1),
                  itemBuilder: (ctx, i) {
                    final sub = _results[i];
                    final busy = _downloading == sub.fileId;
                    return ListTile(
                      dense: true,
                      title: Text(
                        sub.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 12),
                      ),
                      subtitle: Text(
                        '${sub.language}  ·  ↓ ${sub.downloads}',
                        style: const TextStyle(
                            color: Colors.white38, fontSize: 11),
                      ),
                      trailing: busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: kPrimaryColor))
                          : const Icon(Icons.download_outlined,
                              color: Colors.white38, size: 16),
                      onTap: _downloading != null ? null : () => _pick(sub),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

