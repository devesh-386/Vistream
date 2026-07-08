import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import 'services/taskbar_service.dart';

import 'screens/favorites_screen.dart';
import 'screens/home_screen.dart' show HomeScreen, HomeSection;
import 'screens/player_screen.dart';
import 'screens/playlists_screen.dart';
import 'screens/recentlyplayed_screen.dart';
import 'screens/screen_shared.dart';
import 'screens/screen_widgets.dart' show DesktopShell, showAppSnackBar;
import 'screens/settings_screen.dart';
import 'screens/watchlater_screen.dart';
import 'models/db_models.dart'
    show PlaylistRow, PlaylistVideoRow, PlaylistKind, PlaybackPrefsRow;
import 'models/playback_settings.dart';
import 'repositories/app_repositories.dart'
    show PlaylistWithVideos, PlaybackPrefsRepository;
import 'repositories/library_store.dart';
import 'services/database_service.dart';
import 'services/opensubtitles_service.dart';
import 'services/playlist_service.dart';
import 'services/real_scan_service.dart';
import 'services/settings_service.dart';
import 'services/ytdlp_service.dart';

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await windowManager.ensureInitialized();

  // Open the SQLite database before the UI starts so persisted Favorites,
  // Recently Played, Watch Later and Continue Watching are available on load.
  await DatabaseService.instance.init();
  final libraryStore = LibraryStore();
  LibraryStore.setInstance(libraryStore);
  await libraryStore.init();

  // Load persisted settings (theme, brightness, volume, speed, etc.)
  final settingsService = SettingsService();
  await settingsService.loadSettings();

  // Sweep the on-disk subtitle cache: drop files no video's prefs reference
  // anymore, and clear out subtitles from the old temp-dir storage location.
  unawaited(
    PlaybackPrefsRepository()
        .allReferencedSubtitlePaths()
        .then(OpenSubtitlesService.instance.cleanupOrphaned),
  );

  const windowOptions = WindowOptions(
    size: Size(1280, 800),
    minimumSize: Size(900, 600),
    center: true,
    title: 'ViStream',
    titleBarStyle: TitleBarStyle.normal,
  );
  unawaited(windowManager.waitUntilReadyToShow(windowOptions, () async {
    await windowManager.show();
    await windowManager.focus();
  }));

  runApp(VideoPlayerApp(libraryStore: libraryStore, launchArgs: args));
}

class VideoPlayerApp extends StatefulWidget {
  const VideoPlayerApp({
    super.key,
    required this.libraryStore,
    this.scanService,
    this.skipInitialLoad = false,
    this.launchArgs = const [],
  });

  final LibraryStore libraryStore;
  /// Process arguments passed at launch (e.g. `--jump-list=favorites` from a
  /// taskbar jump-list task), used to route to the requested page on startup.
  final List<String> launchArgs;
  /// Optional override used by tests to avoid real disk scanning.
  final LocalVideoScanService? scanService;
  /// When true, skips the initial DB load in initState (used by widget tests
  /// to avoid sqflite isolate calls inside fakeAsync's flushMicrotasks).
  final bool skipInitialLoad;

  @override
  State<VideoPlayerApp> createState() => _VideoPlayerAppState();
}

class _VideoPlayerAppState extends State<VideoPlayerApp> with WindowListener {
  AppThemeMode _themeMode = AppThemeMode.system;
  int _currentIndex = 0;
  int _lastNonPlayerIndex = 0;
  bool _pipActive = false;

  /// Top-left position of the in-app floating PiP. Null until the user drags it,
  /// so it first appears pinned to the bottom-right corner; once moved it stays
  /// where the user left it for the session.
  Offset? _pipOffset;
  HomeSection _homeSection = HomeSection.localStorage;

  /// True while the OS window itself is shrunk into a floating always-on-top
  /// PiP (triggered by minimizing or switching away while a video is active).
  bool _windowPipActive = false;

  /// True while a PiP enter/exit is mid-flight. The window ops inside those
  /// transitions (show/setAlwaysOnTop/restore) themselves fire blur/focus
  /// events; this guard stops those from re-triggering auto-PiP.
  bool _pipTransitioning = false;

  /// Window bounds captured before entering window-PiP, restored on exit.
  Rect? _savedWindowBounds;
  late final LocalVideoScanService _scanService;
  RealLocalVideoScanService? _realScanService;
  VideoItem? _selectedVideo;

  Player? _player;
  VideoController? _videoController;

  // ---------------------------------------------------------------------------
  // Central State: Favorites, Watch Later, Recently Played
  // ---------------------------------------------------------------------------
  final List<VideoItem> _favorites = [];
  final List<VideoItem> _watchLater = [];
  final List<VideoItem> _recentlyPlayed = [];
  final List<VideoItem> _continueWatching = [];

  LibraryStore get _store => widget.libraryStore;

  /// Resume position (seconds) for the currently selected video, resolved
  /// before the player screen is shown.
  int? _resumeSeconds;

  /// Saved subtitle/audio preferences for the current video (Tasks 16 & 14),
  /// resolved before the player screen is shown so they can be restored.
  PlaybackPrefsRow? _playbackPrefs;

  /// Playback queue — the list the current video was launched from — and the
  /// index of the playing item, powering the Next / Previous buttons.
  List<VideoItem> _queue = [];
  int _queueIndex = -1;

  /// Current playback position and duration for live progress bar updates.
  Duration _currentPosition = Duration.zero;
  Duration _totalDuration = Duration.zero;

  // --- Auto-play next ---
  /// Countdown timer for the "Up next in N…" card shown in the full player for
  /// non-playlist queues; null when no countdown is running.
  Timer? _autoNextTimer;

  /// Seconds left on the auto-next countdown (> 0 while the card is showing).
  int _autoNextRemaining = 0;

  /// True while a switch to the next video is in flight, so a single completion
  /// can't trigger more than one advance (and a stray `completed` after the
  /// switch is ignored until real playback resumes).
  bool _advancing = false;

  bool get _hasNext => _queueIndex >= 0 && _queueIndex < _queue.length - 1;
  bool get _hasPrevious => _queueIndex > 0;

  // Earphone / media-key multi-tap state (play/pause button = 1/2/3 taps)
  int _mediaTapCount = 0;
  Timer? _mediaTapTimer;

  /// The playlist currently driving playback, or null when the queue isn't a
  /// playlist. Non-null makes the player show its right-side sidebar; for a
  /// YouTube playlist it also enables the sidebar's refresh button.
  PlaylistRow? _activePlaylist;

  /// True while a playlist is still streaming in, so the sidebar can show a
  /// loading indicator under the rows that have arrived so far.
  bool _playlistLoading = false;

  // Throttle progress writes so we don't hit SQLite on every position tick.
  DateTime _lastProgressWrite = DateTime.fromMillisecondsSinceEpoch(0);

  // ---------------------------------------------------------------------------
  // Playback Settings (brightness, speed, volume, etc.)
  // ---------------------------------------------------------------------------
  late final SettingsService _settingsService;
  late PlaybackSettings _playbackSettings;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    HardwareKeyboard.instance.addHandler(_handleMediaKey);
    _realScanService = widget.scanService == null ? RealLocalVideoScanService() : null;
    _scanService = _realScanService ?? widget.scanService!;
    _settingsService = SettingsService();
    _playbackSettings = _settingsService.settings;
    _themeMode = _playbackSettings.themeMode;
    // Restore the floating PiP to where the user last dragged it. The build
    // clamps this to the current window bounds, so a stale offset from a
    // larger window can never place the PiP off-screen.
    if (_playbackSettings.pipOffsetX != null &&
        _playbackSettings.pipOffsetY != null) {
      _pipOffset = Offset(
        _playbackSettings.pipOffsetX!,
        _playbackSettings.pipOffsetY!,
      );
    }
    if (!widget.skipInitialLoad) {
      _loadPersistedState();
      // React to favorite/watch-later changes from anywhere in the app (player,
      // cards, other screens) so lists update live without a manual Refresh.
      _store.favoritesRevision.addListener(_onFavoritesRevision);
      _store.watchLaterRevision.addListener(_onWatchLaterRevision);
      // Initialize YtDlp database caching and load cached URLs
      YtDlpService.initDatabase(DatabaseService.instance.db).catchError((_) {});
      _startupScan(); // fire-and-forget; runs off the UI thread
      _handleJumpList(); // Check if launched from taskbar jump list
    }
  }

  /// Reloads the favorites list when [LibraryStore.favoritesRevision] bumps.
  void _onFavoritesRevision() {
    _store.loadFavorites().then((favorites) {
      if (!mounted) return;
      setState(() => _favorites
        ..clear()
        ..addAll(favorites));
    });
  }

  /// Reloads the watch-later list when [LibraryStore.watchLaterRevision] bumps.
  void _onWatchLaterRevision() {
    _store.loadWatchLater().then((watchLater) {
      if (!mounted) return;
      setState(() => _watchLater
        ..clear()
        ..addAll(watchLater));
    });
  }

  /// Handles taskbar jump list navigation (--jump-list=favorites|playlists|watchlater)
  void _handleJumpList() {
    final targetPage = TaskbarService.parseJumpListArg(widget.launchArgs);
    if (targetPage != null) {
      Future.delayed(Duration(milliseconds: 500), () {
        switch (targetPage) {
          case 'favorites':
            _navigate(1); // Favorites tab
          case 'playlists':
            _navigate(4); // Playlists tab
          case 'watchlater':
            _navigate(3); // Watch Later tab
          default:
            break;
        }
      });
    }
  }

  /// Kicks off library scanning automatically at launch so videos are available
  /// without the user clicking "Scan All Drives". Two non-blocking passes:
  /// a fast scan of common user folders for an immediate library, then a full
  /// drive scan in the background isolate. The manual button still works.
  Future<void> _startupScan() async {
    try {
      await _scanService.scanDefaultLocations(); // fast: Videos/Downloads/etc.
      await _scanService.scanAllDrives();         // full: every drive, in bg
    } catch (_) {
      // Best-effort — a scan failure must not affect startup.
    }
  }

  /// Loads all persisted lists from SQLite into the in-memory lists that drive
  /// the UI.
  Future<void> _loadPersistedState() async {
    final favorites = await _store.loadFavorites();
    final recent = await _store.loadRecentlyPlayed();
    final watchLater = await _store.loadWatchLater();
    final continueWatching = await _store.loadContinueWatching();
    if (!mounted) return;
    setState(() {
      _favorites
        ..clear()
        ..addAll(favorites);
      _recentlyPlayed
        ..clear()
        ..addAll(recent);
      _watchLater
        ..clear()
        ..addAll(watchLater);
      _continueWatching
        ..clear()
        ..addAll(continueWatching);
    });
  }

  /// Reloads the app's persisted data (Favorites, Watch Later, Recently Played,
  /// Continue Watching) from the store. Wired to the per-page refresh button.
  Future<void> _refreshAll() async {
    await _loadPersistedState();
    if (mounted) showAppSnackBar(context, 'Refreshed');
  }

  @override
  void dispose() {
    try {
      windowManager.removeListener(this);
      HardwareKeyboard.instance.removeHandler(_handleMediaKey);
      if (!widget.skipInitialLoad) {
        _store.favoritesRevision.removeListener(_onFavoritesRevision);
        _store.watchLaterRevision.removeListener(_onWatchLaterRevision);
      }
      _mediaTapTimer?.cancel();
      _autoNextTimer?.cancel();
      _realScanService?.dispose();
      // Deliberately NOT calling _player.stop()/dispose() here. This method
      // only runs as part of the whole app tearing down (window close ->
      // process exit), and starting mpv's native stop/dispose teardown at
      // that exact moment is what caused a crash in ucrtbase.dll/
      // flutter_windows.dll (confirmed by repro testing — every variant that
      // explicitly disposed the player during shutdown crashed, whether
      // awaited or not). The process is about to end regardless, so the OS
      // reclaims every native handle atomically; there's nothing to leak by
      // skipping a graceful in-process teardown here.
      // Clear all lists to help GC
      _continueWatching.clear();
      _recentlyPlayed.clear();
      _favorites.clear();
      _watchLater.clear();
      _queue.clear();
      debugPrint('[VideoPlayerApp] Cleanup complete');
    } catch (e) {
      debugPrint('[VideoPlayerApp] Dispose error: $e');
    }
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Picture-in-Picture (window-level, triggered by minimize)
  // ---------------------------------------------------------------------------

  /// A video is "active" when it's loaded and the user is on the player screen
  /// or already viewing the in-app mini-player.
  bool get _videoActive =>
      _player != null &&
      _selectedVideo != null &&
      (_currentIndex == 6 || _pipActive);

  /// Current playback progress as a fraction (0.0-1.0) for live progress bars.
  double get _liveProgress {
    if (_totalDuration.inMilliseconds <= 0) return 0.0;
    return (_currentPosition.inMilliseconds / _totalDuration.inMilliseconds)
        .clamp(0.0, 1.0);
  }

  @override
  void onWindowMinimize() {
    // Turn a minimize into a floating, always-on-top PiP window when a video is
    // active, so playback stays visible above other apps.
    if (_videoActive && !_windowPipActive) {
      _enterWindowPip();
    }
  }

  @override
  void onWindowBlur() {
    // Switching to another app (Chrome, VS Code, the desktop) while a video is
    // actively playing pops the always-on-top PiP so playback stays visible.
    // Gated on real playback so a paused video doesn't trigger it, and guarded
    // against the focus churn the PiP transition itself causes.
    if (_pipTransitioning || _windowPipActive) return;
    if (_videoActive && _player?.state.playing == true) {
      _enterWindowPip();
    }
  }

  @override
  void onWindowRestore() {
    // If the OS restores the window while in PiP (e.g. taskbar), return to the
    // full player rather than leaving it stuck in the shrunken PiP layout.
    if (_windowPipActive && !_pipTransitioning) {
      _exitWindowPip();
    }
  }

  Future<void> _enterWindowPip() async {
    if (_windowPipActive || _player == null || _selectedVideo == null) return;
    _pipTransitioning = true;
    try {
      // Undo the OS minimize, then capture the normal bounds before shrinking.
      await windowManager.restore();
      _savedWindowBounds = await windowManager.getBounds();
      await windowManager.setTitleBarStyle(
        TitleBarStyle.hidden,
        windowButtonVisibility: false,
      );
      await windowManager.setMinimumSize(const Size(240, 135));
      await windowManager.setSize(const Size(384, 216));
      await windowManager.setAlignment(Alignment.bottomRight);
      await windowManager.setAlwaysOnTop(true);
      await windowManager.setSkipTaskbar(true);
      await windowManager.show();
      if (mounted) setState(() => _windowPipActive = true);
    } catch (_) {
      // If any window op fails, fall back to a normal restored window.
      await windowManager.restore();
      if (mounted) setState(() => _windowPipActive = false);
    } finally {
      _pipTransitioning = false;
    }
  }

  Future<void> _exitWindowPip() async {
    if (!_windowPipActive) return;
    _pipTransitioning = true;
    try {
      await windowManager.setAlwaysOnTop(false);
      await windowManager.setSkipTaskbar(false);
      await windowManager.setTitleBarStyle(
        TitleBarStyle.normal,
        windowButtonVisibility: true,
      );
      await windowManager.setMinimumSize(const Size(900, 600));
      final bounds = _savedWindowBounds;
      if (bounds != null) {
        await windowManager.setBounds(bounds);
      } else {
        await windowManager.setSize(const Size(1280, 800));
        await windowManager.center();
      }
      await windowManager.show();
      await windowManager.focus();
    } catch (_) {
      // ignore — best effort restore
    } finally {
      _pipTransitioning = false;
    }
    if (mounted) {
      setState(() {
        _windowPipActive = false;
        // If the floating in-app PiP isn't already taking over, return directly
        // to the full player so the user sees the video immediately, regardless
        // of which screen _currentIndex was pointing to.
        if (_selectedVideo != null && !_pipActive) {
          _currentIndex = 6;
        }
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Favorites
  // ---------------------------------------------------------------------------
  bool _isFavorite(VideoItem video) =>
      _favorites.any((v) => v.id == video.id);

  void _addToFavorites(VideoItem video) {
    if (!_isFavorite(video)) {
      setState(() => _favorites.insert(0, video));
      _store.addFavorite(video);
    }
  }

  void _removeFromFavorites(VideoItem video) {
    setState(() => _favorites.removeWhere((v) => v.id == video.id));
    _store.removeFavorite(video);
  }

  void _toggleFavorite(VideoItem video) {
    if (_isFavorite(video)) {
      _removeFromFavorites(video);
    } else {
      _addToFavorites(video);
    }
  }

  // ---------------------------------------------------------------------------
  // Watch Later
  // ---------------------------------------------------------------------------
  bool _isWatchLater(VideoItem video) =>
      _watchLater.any((v) => v.id == video.id);

  void _addToWatchLater(VideoItem video) {
    if (!_isWatchLater(video)) {
      setState(() => _watchLater.insert(
            0,
            VideoItem(
              id: video.id,
              displayName: video.displayName,
              sourceType: video.sourceType,
              filePath: video.filePath,
              fileName: video.fileName,
              duration: video.duration,
              durationSeconds: video.durationSeconds,
              resolution: video.resolution,
              fileSizeBytes: video.fileSizeBytes,
              format: video.format,
              thumbnailPath: video.thumbnailPath,
              progress: video.progress,
              lastWatched: video.lastWatched,
              lastPlayed: video.lastPlayed,
              addedDate: DateTime.now(),
              lastModified: video.lastModified,
              sourceDrive: video.sourceDrive,
            ),
          ));
      _store.addWatchLater(video);
    }
  }

  void _removeFromWatchLater(VideoItem video) {
    setState(() => _watchLater.removeWhere((v) => v.id == video.id));
    _store.removeWatchLater(video);
  }

  void _toggleWatchLater(VideoItem video) {
    if (_isWatchLater(video)) {
      _removeFromWatchLater(video);
    } else {
      _addToWatchLater(video);
    }
  }

  // ---------------------------------------------------------------------------
  // Recently Played
  // ---------------------------------------------------------------------------
  void _addToRecentlyPlayed(VideoItem video) {
    setState(() {
      // Remove existing entry for this video (to re-insert at top)
      _recentlyPlayed.removeWhere((v) => v.id == video.id);

      _recentlyPlayed.insert(
        0,
        VideoItem(
          id: video.id,
          displayName: video.displayName,
          sourceType: video.sourceType,
          filePath: video.filePath,
          fileName: video.fileName,
          duration: video.duration,
          durationSeconds: video.durationSeconds,
          resolution: video.resolution,
          fileSizeBytes: video.fileSizeBytes,
          format: video.format,
          thumbnailPath: video.thumbnailPath,
          progress: 0.0,
          lastWatched: DateTime.now(),
          lastPlayed: DateTime.now(),
          addedDate: video.addedDate,
          lastModified: video.lastModified,
          sourceDrive: video.sourceDrive,
        ),
      );
    });
    _store.recordPlayback(video);
  }

  void _clearHistory() {
    setState(() => _recentlyPlayed.clear());
    _store.clearHistory();
  }

  /// Persists playback progress for the current video (throttled), and keeps
  /// the in-memory Continue Watching shelf in sync.
  void _onPlaybackProgress(int positionSeconds, int durationSeconds) {
    final video = _selectedVideo;
    if (video == null || durationSeconds <= 0) return;

    final now = DateTime.now();
    if (now.difference(_lastProgressWrite).inSeconds < 3) return;
    _lastProgressWrite = now;

    _store.saveProgress(
      video,
      positionSeconds: positionSeconds,
      durationSeconds: durationSeconds,
    );
  }

  /// Refreshes the Continue Watching shelf from the database (called when the
  /// user leaves the player so the Home shelf reflects the latest position).
  Future<void> _refreshContinueWatching() async {
    final items = await _store.loadContinueWatching();
    if (!mounted) return;
    setState(() {
      _continueWatching
        ..clear()
        ..addAll(items);
    });
  }

  // ---------------------------------------------------------------------------
  // Navigation & Playback
  // ---------------------------------------------------------------------------
  ThemeMode get _materialThemeMode {
    switch (_themeMode) {
      case AppThemeMode.system:
        return ThemeMode.system;
      case AppThemeMode.light:
        return ThemeMode.light;
      case AppThemeMode.dark:
        return ThemeMode.dark;
    }
  }

  void _navigate(int index) {
    // Leaving the player view drops any pending "Up next" countdown.
    if (_currentIndex == 6 && index != 6) _cancelAutoNext();
    final leavingPlayer = _currentIndex == 6 && index != 6;
    // Switching pages while a video is loaded keeps it playing in the in-app
    // mini-player rather than dropping it. Explicit exit (the player's back /
    // close buttons) routes through _exitPlayer instead, so it won't PiP.
    final autoPip = leavingPlayer && _selectedVideo != null && _player != null;
    setState(() {
      _currentIndex = index;
      if (index != 6) {
        _lastNonPlayerIndex = index;
      }
      if (autoPip) {
        _pipActive = true;
      } else if (leavingPlayer) {
        _selectedVideo = null;
      } else if (index == 6) {
        _pipActive = false; // close floating PiP when opening full player
      }
    });
    // When leaving the player, refresh the Home "Continue Watching" shelf so it
    // reflects the position we just watched to.
    if (leavingPlayer) _refreshContinueWatching();
  }

  /// Explicitly leaves the player (back / close buttons): stops playback and
  /// returns to the last browsing page without entering PiP.
  void _exitPlayer() {
    _cancelAutoNext();
    setState(() {
      _pipActive = false;
      _currentIndex = _lastNonPlayerIndex;
      _selectedVideo = null;
    });
    _player?.stop();
    _refreshContinueWatching();
  }

  /// Plays [video]. When [startOver] is true the saved resume position is
  /// ignored and playback begins at 0; otherwise it resumes where the user
  /// left off.
  Future<void> _playVideo(VideoItem video,
      {bool startOver = false, bool keepView = false}) async {
    // Backstop: never let an unsupported URL (a YouTube channel/@handle/profile
    // page that slipped past the input gate) reach the player. Reuses the shared
    // classifier; supported kinds (video/short/playlist/live) return null (Task 6).
    final raw = video.filePath;
    if (raw != null) {
      final unsupported = YtDlpService.unsupportedReason(raw);
      if (unsupported != null) {
        if (mounted) showAppSnackBar(context, unsupported);
        return;
      }
    }
    // A new video is loading — drop any pending auto-next countdown.
    _cancelAutoNext();
    if (_player == null) {
      _player = Player();
      _videoController = VideoController(_player!);
      // Allow VLC-style volume boost up to 200%. mpv defaults volume-max to
      // 100; raising it lets setVolume() amplify above unity gain.
      final platform = _player!.platform;
      if (platform is NativePlayer) {
        platform.setProperty('volume-max', '200');
        // Disable mpv's own keyboard/media-key handling so all key events
        // reach Flutter's HardwareKeyboard handler instead.
        platform.setProperty('input-media-keys', 'no');
        platform.setProperty('input-vo-keyboard', 'no');
        platform.setProperty('input-default-bindings', 'no');
      }
      // Listen to position and duration for live progress updates in History
      _player!.stream.position.listen((pos) {
        if (mounted) {
          setState(() => _currentPosition = pos);
        }
        // Real playback resumed → the previous advance is finished; allow the
        // next end-of-video to trigger auto-next again.
        if (pos.inMilliseconds > 0) _advancing = false;
      });
      _player!.stream.duration.listen((dur) {
        if (mounted) {
          setState(() => _totalDuration = dur);
        }
      });
      // Auto-play next when a video reaches its end.
      _player!.stream.completed.listen((completed) {
        if (completed && mounted) _onPlaybackCompleted();
      });
    }

    _addToRecentlyPlayed(video);

    // Resolve any saved resume position before showing the player so it can
    // seek straight to where the user left off — unless Start Over was chosen,
    // in which case force 0 so playback begins at the start.
    final resume = startOver ? 0 : (await _store.resumePosition(video) ?? 0);
    // Saved subtitle/audio preferences for this video (Tasks 16 & 14).
    final prefs = await _store.loadPlaybackPrefs(video);
    if (!mounted) return;
    setState(() {
      _resumeSeconds = resume;
      _playbackPrefs = prefs;
      _selectedVideo = video;
      // keepView keeps the current surface (in-app PiP or window-PiP) when
      // auto-advancing, so a finished video silently rolls to the next without
      // yanking the user back to the full player.
      if (!keepView) {
        _currentIndex = 6; // Player screen
        _pipActive = false; // Close PiP when loading the full player
      }
    });
    // If Start Over targets the video already loaded in the shared player, the
    // player reuses it at its current position — force it back to the start.
    if (startOver) {
      _player?.seek(Duration.zero);
    }
    // In PiP / window-PiP the full PlayerScreen is unmounted, so nothing drives
    // the media load — without this the next video's title changes but it never
    // actually opens/plays until the user returns to the full player. Drive the
    // load from here instead so auto-advance keeps playing inside PiP.
    if (keepView) {
      unawaited(_loadIntoPlayer(video, resume));
    }
    _prefetchNeighbors();
  }

  /// Loads [video] straight into the shared player for the PiP case (see the
  /// keepView branch above). Mirrors PlayerScreen._loadVideo's core: stop →
  /// resolve YouTube/social URLs → open paused → attach DASH audio → play →
  /// seek resume. On failure (can't show an error overlay in PiP) it rolls on to
  /// the next queue item so a dead video doesn't freeze the floating window.
  Future<void> _loadIntoPlayer(VideoItem video, int resumeSeconds) async {
    final player = _player;
    final raw = video.filePath;
    if (player == null || raw == null || raw.isEmpty) return;
    try {
      await player.stop();
      String path = raw;
      String? audioUrl;
      if (YtDlpService.needsResolving(path)) {
        final resolved = await YtDlpService.resolveUrl(path);
        path = resolved.videoUrl;
        audioUrl = resolved.audioUrl;
      }
      // The user may have navigated / advanced again while we resolved.
      if (!mounted || _selectedVideo?.id != video.id) return;
      await player.open(Media(path), play: false);
      if (audioUrl != null) await _attachPipAudio(player, audioUrl);
      player.setVolume(_playbackSettings.volume);
      // Keep PlayerScreen's fast-path ID in sync so a window-PiP restore
      // doesn't mistake this new video for the old one and restart it.
      PlayerScreen.markVideoLoaded(video.id);
      await player.play();
      if (resumeSeconds > 0) {
        for (var i = 0;
            i < 20 && player.state.duration == Duration.zero;
            i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        if (_selectedVideo?.id == video.id) {
          await player.seek(Duration(seconds: resumeSeconds));
        }
      }
    } catch (_) {
      if (mounted && _hasNext && _selectedVideo?.id == video.id) {
        _advancing = true;
        _playNext(keepView: true);
      }
    }
  }

  /// Attaches a YouTube DASH audio-only stream to the shared player (PiP path),
  /// waiting until the video file has loaded so mpv has a target. Uses the
  /// positional `audio-add` command so commas in googlevideo URLs are safe.
  Future<void> _attachPipAudio(Player player, String audioUrl) async {
    for (var i = 0; i < 50; i++) {
      final s = player.state;
      if (s.duration > Duration.zero || s.playing) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    try {
      final np = player.platform as NativePlayer;
      await np.command(['audio-add', audioUrl, 'select']);
    } catch (_) {}
  }

  /// Warms the yt-dlp resolve cache for the previous/next queue items so the
  /// player can switch to them near-instantly. Fire-and-forget; network items
  /// only.
  void _prefetchNeighbors() {
    // yt-dlp resolves are network-bound and run concurrently for free, so warm
    // a small window around the current item — mostly forward, since Next is the
    // common move — to make in-playlist switches instant.
    for (final i in [
      _queueIndex - 1,
      _queueIndex + 1,
      _queueIndex + 2,
      _queueIndex + 3,
    ]) {
      if (i < 0 || i >= _queue.length) continue;
      final path = _queue[i].filePath;
      if (path != null && YtDlpService.needsResolving(path)) {
        YtDlpService.prefetch(path);
      }
    }
  }

  /// Plays [video] as part of [queue], so the player's Next / Previous buttons
  /// can walk the same list the video was launched from.
  void _playFromQueue(List<VideoItem> queue, VideoItem video,
      {bool startOver = false}) {
    // A plain queue play is not a playlist — drop the sidebar unless a playlist
    // play sets it again right after.
    _activePlaylist = null;
    _queue = List.of(queue);
    _queueIndex = _queue.indexWhere((v) => v.id == video.id);
    if (_queueIndex < 0) {
      // Video isn't in the provided list — fall back to a single-item queue.
      _queue = [video];
      _queueIndex = 0;
    }
    _playVideo(video, startOver: startOver);
  }

  /// Updates a video that was played instantly with a placeholder name once its
  /// real title/thumbnail resolves in the background. The id is unchanged, so
  /// the player just refreshes its header — it does not reload the stream.
  void _updateVideoMetadata(VideoItem updated) {
    if (!mounted) return;
    setState(() {
      if (_selectedVideo?.id == updated.id) _selectedVideo = updated;
      final qi = _queue.indexWhere((v) => v.id == updated.id);
      if (qi >= 0) _queue[qi] = updated;
      final ri = _recentlyPlayed.indexWhere((v) => v.id == updated.id);
      if (ri >= 0) _recentlyPlayed[ri] = updated;
      // Also refresh the saved lists so a URL added to Watch Later / Favorites
      // before its metadata arrived gets the real title + thumbnail.
      final wi = _watchLater.indexWhere((v) => v.id == updated.id);
      if (wi >= 0) {
        _watchLater[wi] = updated;
        _store.addWatchLater(updated); // upserts the row's metadata
      }
      final fi = _favorites.indexWhere((v) => v.id == updated.id);
      if (fi >= 0) {
        _favorites[fi] = updated;
        _store.addFavorite(updated);
      }
    });
    // Re-persist the catalog/videos row so the real title + thumbnail + duration
    // overwrite the fallback that recordPlayback wrote at play time. Without
    // this the videos table keeps 'youtu.be - <id>' forever (the Play path never
    // re-upserted it — only Watch Later / Favorites did, above).
    _store.persistMetadata(updated);
  }

  /// Jumps to a specific index in the active queue (used by the player's
  /// playlist sidebar when the user taps a different video).
  void _playQueueIndex(int index) {
    if (index < 0 || index >= _queue.length) return;
    _queueIndex = index;
    _playVideo(_queue[index]);
  }

  /// Handles a pasted YouTube playlist URL.
  ///
  /// If the URL names a specific video (`watch?v=…&list=…`), that video starts
  /// playing immediately for an instant start, and the rest of the playlist is
  /// loaded in the background to fill the sidebar — matching YouTube's feel.
  /// A bare `playlist?list=…` (no `v=`) imports first, then plays video #1.
  Future<void> _importAndPlayPlaylist(String url) async {
    if (!mounted) return;
    final videoId = Uri.tryParse(url)?.queryParameters['v'];

    if (videoId != null && videoId.isNotEmpty) {
      // Instant start: play the named video now, attach the playlist after.
      final item = VideoItem(
        id: 'pl_$videoId',
        displayName: 'Loading…',
        sourceType: VideoSourceType.youtube,
        filePath: 'https://www.youtube.com/watch?v=$videoId',
      );
      _queue = [item];
      _queueIndex = 0;
      _activePlaylist = null; // sidebar appears once the playlist resolves
      _playVideo(item);
      _attachPlaylistInBackground(url, videoId);
      return;
    }

    // No specific video — must fetch the list before anything can play.
    showAppSnackBar(context, 'Loading playlist…');
    try {
      final data = await PlaylistService().importPlaylist(url);
      if (!mounted) return;
      if (data.videos.isEmpty) {
        showAppSnackBar(context, 'No videos found in this playlist.');
        return;
      }
      final items = data.videos.map(_playlistVideoToItem).toList();
      _queue = items;
      _queueIndex = 0;
      _activePlaylist = data.playlist;
      _playVideo(items.first);
    } on PlaylistException catch (e) {
      if (mounted) showAppSnackBar(context, e.message);
    } catch (e) {
      if (mounted) showAppSnackBar(context, 'Could not import playlist: $e');
    }
  }

  /// Loads the playlist after instant playback has started. The sidebar shell
  /// appears immediately (with the playing video) and then fills in live, row
  /// by row, as yt-dlp streams the list — without restarting playback.
  Future<void> _attachPlaylistInBackground(String url, String videoId) async {
    // Show the sidebar shell right away with a loading title + the current
    // video, so it appears instantly rather than after the whole list loads.
    setState(() {
      _activePlaylist = const PlaylistRow(
        youtubePlaylistId: '',
        title: 'Loading playlist…',
        sourceType: PlaylistKind.youtube,
      );
      _playlistLoading = true;
    });

    final items = <VideoItem>[];
    try {
      await PlaylistService().importPlaylistStreaming(
        url,
        onPlaylistInfo: (pl) {
          if (!mounted) return;
          setState(() => _activePlaylist = pl);
        },
        onVideo: (row, index) {
          if (!mounted) return;
          items.add(_playlistVideoToItem(row));
          setState(() {
            _queue = List.of(items);
            final idx = items.indexWhere((v) => v.id == 'pl_$videoId');
            if (idx >= 0) {
              _queueIndex = idx;
              // Same id as the playing item → updates title, no reload.
              if (_selectedVideo?.id == items[idx].id) {
                _selectedVideo = items[idx];
              }
            }
          });
        },
      );
    } catch (_) {
      // Playlist failed to load (e.g. an empty/invalid Mix) — drop the sidebar
      // shell if nothing arrived, leaving the single video playing on its own.
      if (mounted && items.isEmpty) setState(() => _activePlaylist = null);
    } finally {
      if (mounted) setState(() => _playlistLoading = false);
    }
  }

  /// Plays an already-stored playlist (from the Playlists page) as a queue with
  /// the sidebar enabled.
  void _playStoredPlaylist(PlaylistWithVideos data, {int startIndex = 0}) {
    if (data.videos.isEmpty) return;
    final items = data.videos.map(_playlistVideoToItem).toList();
    _queue = items;
    _queueIndex = startIndex.clamp(0, items.length - 1);
    _activePlaylist = data.playlist;
    _playVideo(items[_queueIndex]);
  }

  /// Re-imports the active YouTube playlist to refresh its videos and
  /// thumbnails, updating the sidebar in place without interrupting playback.
  Future<void> _refreshActivePlaylist() async {
    final pl = _activePlaylist;
    if (pl == null || pl.isLocal) return;
    showAppSnackBar(context, 'Refreshing playlist…');
    try {
      final url =
          'https://www.youtube.com/playlist?list=${pl.youtubePlaylistId}';
      final data = await PlaylistService().importPlaylist(url);
      if (!mounted) return;
      final items = data.videos.map(_playlistVideoToItem).toList();
      if (items.isEmpty) return;
      setState(() {
        _queue = items;
        _queueIndex = _queueIndex.clamp(0, items.length - 1);
        _activePlaylist = data.playlist;
      });
      showAppSnackBar(context, 'Playlist refreshed');
    } catch (e) {
      if (mounted) showAppSnackBar(context, 'Refresh failed: $e');
    }
  }

  /// Converts a stored playlist video row into a playable [VideoItem]. Local
  /// playlist entries store a file path; YouTube entries store a video id that
  /// we expand into a watch URL for yt-dlp to resolve.
  VideoItem _playlistVideoToItem(PlaylistVideoRow v) {
    final key = v.youtubeVideoId;
    // Local entries store a filesystem path (drive letter or slashes); YouTube
    // entries store a bare 11-char video id we expand into a watch URL.
    final isLocal = key.contains(r'\') || key.contains('/');
    final path = isLocal ? key : 'https://www.youtube.com/watch?v=$key';
    return VideoItem(
      id: isLocal ? key : 'pl_$key',
      displayName: v.title,
      sourceType: isLocal ? VideoSourceType.local : VideoSourceType.youtube,
      filePath: path,
      thumbnailPath: v.thumbnail,
    );
  }

  /// Plays a one-off video with no surrounding queue (Next/Previous disabled).
  void _playSingle(VideoItem video, {bool startOver = false}) =>
      _playFromQueue([video], video, startOver: startOver);

  /// Home-screen play: Continue Watching items walk that shelf as a queue;
  /// URL / one-off plays get a single-item queue.
  void _playFromHome(VideoItem video) {
    if (_continueWatching.any((v) => v.id == video.id)) {
      _playFromQueue(_continueWatching, video);
    } else {
      _playSingle(video);
    }
  }

  /// Plays a Continue Watching shelf item, honoring the user's Resume vs
  /// Start Over choice.
  void _playContinue(VideoItem video, bool startOver) =>
      _playFromQueue(_continueWatching, video, startOver: startOver);

  void _playNext({bool keepView = false}) {
    if (!_hasNext) return;
    _queueIndex++;
    _playVideo(_queue[_queueIndex], keepView: keepView);
  }

  // ---------------------------------------------------------------------------
  // PiP media controls (Task 8): when the mini-player is active, the arrow keys
  // drive playback instead of navigating the surrounding UI.
  // ---------------------------------------------------------------------------

  /// Handles earphone button presses and hardware media keys.
  ///
  /// Standard single-button earphone protocol (counts taps in a 350 ms window):
  ///   1 tap  → play / pause
  ///   2 taps → next track, or skip +10 s when there is no next item
  ///   3 taps → previous track, or skip −10 s when there is no previous item
  ///
  /// Dedicated track-next / track-previous / stop keys fire immediately without
  /// waiting for the debounce window.
  bool _handleMediaKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (_player == null) return false;

    final key = event.logicalKey;
    final inPip = _pipActive || _windowPipActive;

    // Dedicated hardware keys — act immediately, no multi-tap delay.
    if (key == LogicalKeyboardKey.mediaTrackNext) {
      if (_hasNext) { _playNext(keepView: inPip); } else { _pipSeekBy(10); }
      return true;
    }
    if (key == LogicalKeyboardKey.mediaTrackPrevious) {
      if (_hasPrevious) { _playPrevious(keepView: inPip); } else { _pipSeekBy(-10); }
      return true;
    }
    if (key == LogicalKeyboardKey.mediaStop) {
      _player?.stop();
      return true;
    }
    if (key == LogicalKeyboardKey.audioVolumeUp) {
      _pipChangeVolume(5);
      return true;
    }
    if (key == LogicalKeyboardKey.audioVolumeDown) {
      _pipChangeVolume(-5);
      return true;
    }

    // Play/pause button: collect taps within a debounce window, then commit.
    // Capture inPip now — the timer fires 350ms later and state may have changed.
    if (key == LogicalKeyboardKey.mediaPlayPause) {
      _mediaTapCount++;
      _mediaTapTimer?.cancel();
      _mediaTapTimer = Timer(const Duration(milliseconds: 350), () {
        final taps = _mediaTapCount;
        _mediaTapCount = 0;
        if (!mounted) return;
        if (taps == 1) {
          _player?.playOrPause();
        } else if (taps == 2) {
          if (_hasNext) { _playNext(keepView: inPip); } else { _pipSeekBy(10); }
        } else {
          // 3+ taps → go back
          if (_hasPrevious) {
            _playPrevious(keepView: inPip);
          } else {
            // No previous item — restart from beginning.
            _player?.seek(Duration.zero);
          }
        }
      });
      return true;
    }

    return false;
  }

  void _pipSeekBy(int seconds) {
    final player = _player;
    if (player == null) return;
    var target = _currentPosition + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (_totalDuration > Duration.zero && target > _totalDuration) {
      target = _totalDuration;
    }
    player.seek(target);
  }

  void _pipChangeVolume(double delta) {
    final player = _player;
    if (player == null) return;
    final next = (_playbackSettings.volume + delta).clamp(0.0, 200.0);
    setState(() => _playbackSettings = _playbackSettings.copyWith(volume: next));
    player.setVolume(next);
    _settingsService.saveSettings(_playbackSettings);
  }

  void _playPrevious({bool keepView = false}) {
    if (!_hasPrevious) return;
    _queueIndex--;
    _playVideo(_queue[_queueIndex], keepView: keepView);
  }

  // ---------------------------------------------------------------------------
  // Auto-play next
  // ---------------------------------------------------------------------------

  /// Called when the current video reaches its end. Playlists advance silently;
  /// other queues show a 5-second cancelable countdown in the full player but
  /// advance silently while in PiP (where the card would be cramped). A lone
  /// video with no next item simply stops on its last frame.
  void _onPlaybackCompleted() {
    if (_advancing) return;
    final inPip = _pipActive || _windowPipActive;
    if (!_hasNext) {
      // End of queue: loop the playlist back to the first item when in PiP so
      // the mini-player keeps running unattended.
      if (inPip && _activePlaylist != null && _queue.isNotEmpty) {
        _advancing = true;
        _queueIndex = 0;
        _playVideo(_queue[0], keepView: true);
      }
      return;
    }
    if (_activePlaylist != null || inPip) {
      _advanceNext(keepView: inPip);
    } else {
      _startAutoNextCountdown();
    }
  }

  void _advanceNext({bool keepView = false}) {
    _cancelAutoNext();
    _advancing = true;
    _playNext(keepView: keepView);
  }

  void _startAutoNextCountdown() {
    _autoNextTimer?.cancel();
    setState(() => _autoNextRemaining = 5);
    _autoNextTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() => _autoNextRemaining--);
      if (_autoNextRemaining <= 0) {
        timer.cancel();
        _advanceNext();
      }
    });
  }

  void _cancelAutoNext() {
    _autoNextTimer?.cancel();
    _autoNextTimer = null;
    if (_autoNextRemaining != 0 && mounted) {
      setState(() => _autoNextRemaining = 0);
    } else {
      _autoNextRemaining = 0;
    }
  }

  ThemeData _buildTheme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    var scheme = ColorScheme.fromSeed(
      seedColor: kPrimaryColor,
      brightness: brightness,
    );
    // In dark mode, ground the palette in the elegant navy/charcoal reference:
    // a deep navy canvas with near-black charcoal panels and an azure accent.
    if (isDark) {
      scheme = scheme.copyWith(
        primary: kPrimaryColor,
        surface: kSurfaceDark,
      );
    }

    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: isDark ? kBackgroundDark : kBackgroundLight,
    );

    return base.copyWith(
      textTheme: GoogleFonts.interTextTheme(base.textTheme),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: kPrimaryColor,
          foregroundColor: Colors.white,
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: kPrimaryColor,
        thumbColor: kPrimaryColor,
        overlayColor: kPrimaryColor.withValues(alpha: 0.12),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // When the window itself is in PiP mode, the whole window IS the mini
    // player — render only the video with drag + restore/close controls.
    if (_windowPipActive &&
        _player != null &&
        _videoController != null &&
        _selectedVideo != null) {
      return MaterialApp(
        title: 'ViStream',
        debugShowCheckedModeBanner: false,
        themeMode: _materialThemeMode,
        theme: _buildTheme(Brightness.light),
        darkTheme: _buildTheme(Brightness.dark),
        home: Scaffold(
          backgroundColor: Colors.black,
          body: _WindowPiP(
            video: _selectedVideo!,
            player: _player!,
            videoController: _videoController!,
            onRestore: _exitWindowPip,
            onClose: () {
              _player?.stop();
              setState(() {
                _pipActive = false;
                _currentIndex = _lastNonPlayerIndex;
              });
              _exitWindowPip();
            },
          ),
        ),
      );
    }

    return MaterialApp(
      title: 'ViStream',
      debugShowCheckedModeBanner: false,
      themeMode: _materialThemeMode,
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      home: Scaffold(
        // App-wide Previous/Next: Ctrl+Left / Ctrl+Right walk the active queue
        // from any screen. The player ignores Ctrl+arrows so they bubble here.
        body: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowRight, control: true):
                () {
              if (_hasNext) _playNext();
            },
            const SingleActivator(LogicalKeyboardKey.arrowLeft, control: true):
                () {
              if (_hasPrevious) _playPrevious();
            },
            // While the in-app mini-player is active, reserve the arrow keys for
            // media control so they don't drift focus into settings or other UI
            // (Task 8). When no PiP is active these bindings are omitted and
            // normal directional navigation remains.
            if (_pipActive) ...{
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  _pipSeekBy(-10),
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  _pipSeekBy(10),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  _pipChangeVolume(5),
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  _pipChangeVolume(-5),
            },
          },
          child: Focus(
            child: LayoutBuilder(
              builder: (context, constraints) {
                const pipW = 320.0;
                const pipH = 180.0;
                const margin = 24.0;
                // Furthest top-left the PiP can sit while staying fully visible.
                final maxX =
                    math.max(margin, constraints.maxWidth - pipW - margin);
                final maxY =
                    math.max(margin, constraints.maxHeight - pipH - margin);
                // Null offset → bottom-right default; otherwise clamp the dragged
                // position so it can never be pushed off-screen.
                final base = _pipOffset ?? Offset(maxX, maxY);
                final pos = Offset(
                  base.dx.clamp(margin, maxX),
                  base.dy.clamp(margin, maxY),
                );
                return Stack(
                  children: [
                    _buildScreen(),
                    if (_pipActive &&
                        _selectedVideo != null &&
                        _player != null &&
                        _videoController != null)
                      Positioned(
                        left: pos.dx,
                        top: pos.dy,
                        width: pipW,
                        height: pipH,
                        child: _FloatingPiP(
                          video: _selectedVideo!,
                          player: _player!,
                          videoController: _videoController!,
                          onDrag: (delta) {
                            setState(() {
                              _pipOffset = Offset(
                                (pos.dx + delta.dx).clamp(margin, maxX),
                                (pos.dy + delta.dy).clamp(margin, maxY),
                              );
                            });
                          },
                          onDragEnd: () {
                            // Persist the final PiP spot so it comes back in
                            // the same place after an app restart.
                            final o = _pipOffset;
                            if (o == null) return;
                            _playbackSettings = _playbackSettings.copyWith(
                              pipOffsetX: o.dx,
                              pipOffsetY: o.dy,
                            );
                            _settingsService.saveSettings(_playbackSettings);
                          },
                          onClose: () {
                            setState(() {
                              _pipActive = false;
                            });
                            _player?.stop();
                          },
                          onRestore: () {
                            setState(() {
                              _pipActive = false;
                              _currentIndex = 6; // Restore to player screen
                            });
                          },
                        ),
                      ),
                    // "Up next in N…" card — only in the full player; PiP and
                    // playlists advance silently.
                    if (_autoNextRemaining > 0 &&
                        _currentIndex == 6 &&
                        !_pipActive &&
                        !_windowPipActive &&
                        _hasNext)
                      Positioned(
                        right: 32,
                        bottom: 32,
                        child: _AutoNextCard(
                          title: _queue[_queueIndex + 1].displayName,
                          seconds: _autoNextRemaining,
                          onCancel: _cancelAutoNext,
                          onPlayNow: () => _advanceNext(),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildScreen() {
    switch (_currentIndex) {
      case 0:
        return HomeScreen(
          onNavigate: _navigate,
          scanService: _scanService,
          thumbnailService: _realScanService?.thumbnailService,
          recentVideos: _recentlyPlayed,
          continueWatching: _continueWatching,
          onVideoSelected: _playFromHome,
          onLibraryVideoSelected: _playFromQueue,
          onContinueWatchingPlay: _playContinue,
          onAddToFavorites: _addToFavorites,
          onAddToWatchLater: _addToWatchLater,
          onPlaylistUrl: _importAndPlayPlaylist,
          onVideoMetadataResolved: _updateVideoMetadata,
          onRefresh: _refreshAll,
          initialSection: _homeSection,
          onSectionChanged: (s) => setState(() => _homeSection = s),
        );
      case 1:
        return FavoritesScreen(
          onNavigate: _navigate,
          thumbnailService: _realScanService?.thumbnailService,
          videos: _favorites,
          activeVideoId: _selectedVideo?.id,
          liveProgress: _liveProgress,
          onVideoSelected: (v) => _playFromQueue(_favorites, v),
          onRemoveFavorite: _removeFromFavorites,
          onAddToWatchLater: _addToWatchLater,
          onRefresh: _refreshAll,
        );
      case 2:
        return RecentlyPlayedScreen(
          onNavigate: _navigate,
          thumbnailService: _realScanService?.thumbnailService,
          videos: _recentlyPlayed,
          activeVideoId: _selectedVideo?.id,
          liveProgress: _liveProgress,
          onVideoSelected: (v) => _playFromQueue(_recentlyPlayed, v),
          onPlayWithMode: (v, startOver) =>
              _playFromQueue(_recentlyPlayed, v, startOver: startOver),
          onGetResumeSeconds: _store.resumePosition,
          onClearProgress: (video) async {
            await _store.clearProgress(video);
            await _refreshContinueWatching();
          },
          onRefresh: _refreshAll,
        );
      case 3:
        return WatchLaterScreen(
          onNavigate: _navigate,
          thumbnailService: _realScanService?.thumbnailService,
          videos: _watchLater,
          activeVideoId: _selectedVideo?.id,
          liveProgress: _liveProgress,
          onVideoSelected: (v) => _playFromQueue(_watchLater, v),
          onRemoveVideo: _removeFromWatchLater,
          onMoveToFavorites: (video) {
            _removeFromWatchLater(video);
            _addToFavorites(video);
          },
          onRefresh: _refreshAll,
        );
      case 4:
        return PlaylistsScreen(
          onNavigate: _navigate,
          onPlayPlaylist: (data, {startIndex = 0}) =>
              _playStoredPlaylist(data, startIndex: startIndex),
        );
      case 5:
        return SettingsScreen(
          onNavigate: _navigate,
          themeMode: _themeMode,
          onThemeModeChanged: (mode) {
            setState(() {
              _themeMode = mode;
              _playbackSettings = _playbackSettings.copyWith(themeMode: mode);
            });
            _settingsService.saveSettings(_playbackSettings);
          },
          playbackSettings: _playbackSettings,
          onPlaybackSettingsChanged: (settings) {
            setState(() => _playbackSettings = settings);
            _settingsService.saveSettings(settings);
          },
          scanService: _scanService,
          favoriteCount: _favorites.length,
          recentlyPlayedCount: _recentlyPlayed.length,
          watchLaterCount: _watchLater.length,
          onClearHistory: _clearHistory,
          onRefresh: _refreshAll,
        );
      case 6:
        if (_selectedVideo == null) {
          return _NoVideoPlaceholder(onNavigate: _navigate);
        }
        if (_player == null || _videoController == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return PlayerScreen(
          onNavigate: _navigate,
          video: _selectedVideo,
          player: _player!,
          videoController: _videoController!,
          isFavorite: _selectedVideo != null && _isFavorite(_selectedVideo!),
          isWatchLater:
              _selectedVideo != null && _isWatchLater(_selectedVideo!),
          resumeFromSeconds: _resumeSeconds,
          playbackPrefs: _playbackPrefs,
          playbackSettings: _playbackSettings,
          onPlaybackSettingsChanged: (settings) {
            setState(() => _playbackSettings = settings);
            _settingsService.saveSettings(settings);
          },
          onProgress: _onPlaybackProgress,
          onToggleFavorite: () {
            if (_selectedVideo != null) _toggleFavorite(_selectedVideo!);
          },
          onToggleWatchLater: () {
            if (_selectedVideo != null) _toggleWatchLater(_selectedVideo!);
          },
          onPiPToggle: () {
            setState(() {
              _pipActive = true;
              _currentIndex = _lastNonPlayerIndex;
            });
          },
          onExitPlayer: _exitPlayer,
          onNext: _hasNext ? _playNext : null,
          onPrevious: _hasPrevious ? _playPrevious : null,
          playlistTitle: _activePlaylist?.title,
          playlistVideos: _activePlaylist != null ? _queue : null,
          currentPlaylistIndex: _queueIndex,
          playlistLoading: _playlistLoading,
          onPlaylistVideoTap: _playQueueIndex,
          onRefreshPlaylist:
              (_activePlaylist != null && !_activePlaylist!.isLocal)
                  ? _refreshActivePlaylist
                  : null,
        );
      default:
        return HomeScreen(
          onNavigate: _navigate,
          scanService: _scanService,
          thumbnailService: _realScanService?.thumbnailService,
          recentVideos: _recentlyPlayed,
          continueWatching: _continueWatching,
          onVideoSelected: _playFromHome,
          onLibraryVideoSelected: _playFromQueue,
          onContinueWatchingPlay: _playContinue,
          onAddToFavorites: _addToFavorites,
          onAddToWatchLater: _addToWatchLater,
          onPlaylistUrl: _importAndPlayPlaylist,
          onVideoMetadataResolved: _updateVideoMetadata,
          onRefresh: _refreshAll,
        );
    }
  }
}

/// Shown on the Player tab when no video has been opened yet.
class _NoVideoPlaceholder extends StatelessWidget {
  const _NoVideoPlaceholder({required this.onNavigate});
  final ValueChanged<int> onNavigate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DesktopShell(
      selectedIndex: 6,
      onNavigate: onNavigate,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.play_circle_outline,
                size: 72,
                color:
                    theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35)),
            const SizedBox(height: 20),
            Text('No video playing',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                )),
            const SizedBox(height: 8),
            Text('Go to Home and pick a video to play.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant
                      .withValues(alpha: 0.7),
                )),
            const SizedBox(height: 24),
            FilledButton.icon(
              icon: const Icon(Icons.home_outlined, size: 18),
              label: const Text('Go to Home'),
              onPressed: () => onNavigate(0),
            ),
          ],
        ),
      ),
    );
  }
}

/// Formats a Duration as `h:mm:ss` / `m:ss` for compact PiP time labels.
String _pipFmt(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes % 60;
  final s = d.inSeconds % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
}

/// YouTube-style "Up next in N…" card shown bottom-right of the full player
/// when a non-playlist video ends. Cancel keeps the last frame; Play now skips
/// the countdown.
class _AutoNextCard extends StatelessWidget {
  const _AutoNextCard({
    required this.title,
    required this.seconds,
    required this.onCancel,
    required this.onPlayNow,
  });

  final String title;
  final int seconds;
  final VoidCallback onCancel;
  final VoidCallback onPlayNow;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.88),
      borderRadius: BorderRadius.circular(12),
      elevation: 8,
      child: Container(
        width: 320,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kPrimaryColor.withValues(alpha: 0.5)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Up next in $seconds…',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                InkWell(
                  onTap: onCancel,
                  borderRadius: BorderRadius.circular(20),
                  child: const Padding(
                    padding: EdgeInsets.all(2),
                    child: Icon(Icons.close, color: Colors.white70, size: 18),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: onPlayNow,
                  icon: const Icon(Icons.play_arrow, size: 18),
                  label: const Text('Play now'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: onCancel,
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FloatingPiP extends StatefulWidget {
  const _FloatingPiP({
    required this.video,
    required this.player,
    required this.videoController,
    required this.onClose,
    required this.onRestore,
    this.onDrag,
    this.onDragEnd,
  });

  final VideoItem video;
  final Player player;
  final VideoController videoController;
  final VoidCallback onClose;
  final VoidCallback onRestore;

  /// Called with the pointer delta while dragging the mini-player body, so the
  /// parent can reposition it. Null disables dragging.
  final void Function(Offset delta)? onDrag;

  /// Fires once when a drag gesture finishes — the parent persists the final
  /// PiP position here (persisting per-delta would write the settings file on
  /// every pointer tick).
  final VoidCallback? onDragEnd;

  @override
  State<_FloatingPiP> createState() => _FloatingPiPState();
}

class _FloatingPiPState extends State<_FloatingPiP> {
  bool _hovered = false;
  bool _isPlaying = false;
  // Fraction 0–1 used by the slider; frozen while the user is dragging.
  double _fraction = 0.0;
  Duration _currentPos = Duration.zero;
  Duration _duration = Duration.zero;
  // Drag-stable scrubbing: prevent the position stream from overwriting the
  // slider thumb while the user is holding it down.
  bool _isDragging = false;
  double _dragFraction = 0.0;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;

  @override
  void initState() {
    super.initState();
    try {
      _isPlaying = widget.player.state.playing;
      _playingSub = widget.player.stream.playing.listen(
        (playing) {
          try {
            if (mounted) setState(() => _isPlaying = playing);
          } catch (e) {
            debugPrint('[PiP] Error in playing listener: $e');
          }
        },
        onError: (e) => debugPrint('[PiP] Stream error: $e'),
      );

      _duration = widget.player.state.duration;
      _durationSub = widget.player.stream.duration.listen(
        (dur) {
          try {
            if (mounted) setState(() => _duration = dur);
          } catch (e) {
            debugPrint('[PiP] Error in duration listener: $e');
          }
        },
        onError: (e) => debugPrint('[PiP] Duration stream error: $e'),
      );

      _positionSub = widget.player.stream.position.listen(
        (pos) {
          try {
            if (mounted && !_isDragging) {
              setState(() {
                _currentPos = pos;
                if (_duration.inMilliseconds > 0) {
                  _fraction = (pos.inMilliseconds / _duration.inMilliseconds)
                      .clamp(0.0, 1.0);
                }
              });
            }
          } catch (e) {
            debugPrint('[PiP] Error in position listener: $e');
          }
        },
        onError: (e) => debugPrint('[PiP] Position stream error: $e'),
      );
    } catch (e) {
      debugPrint('[PiP] Error in initState: $e');
    }
  }

  @override
  void dispose() {
    _playingSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kPrimaryColor.withValues(alpha: 0.5), width: 1.5),
          boxShadow: const [
            BoxShadow(
              color: Colors.black54,
              blurRadius: 16,
              offset: Offset(0, 8),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Drag the mini-player body to move it; double-click to jump back to
            // the full player. The hover controls (buttons/slider) sit above this
            // as separate children, so they keep their own gestures.
            GestureDetector(
              onDoubleTap: widget.onRestore,
              onPanUpdate: widget.onDrag == null
                  ? null
                  : (details) => widget.onDrag!(details.delta),
              onPanEnd:
                  widget.onDragEnd == null ? null : (_) => widget.onDragEnd!(),
              child: MouseRegion(
                cursor: widget.onDrag == null
                    ? MouseCursor.defer
                    : SystemMouseCursors.move,
                child: Video(
                  controller: widget.videoController,
                  fill: Colors.black,
                  controls: NoVideoControls,
                ),
              ),
            ),
            if (_hovered) ...[
              // Dim scrim for contrast. IgnorePointer so it never swallows the
              // drag gesture on the video body below it — without this, the PiP
              // can't be moved while hovered (i.e. whenever you're grabbing it).
              IgnorePointer(child: Container(color: Colors.black26)),
              // Top Bar — doubles as a drag handle: panning it moves the PiP,
              // while the buttons keep their own taps.
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: widget.onDrag == null
                      ? null
                      : (details) => widget.onDrag!(details.delta),
                  onPanEnd: widget.onDragEnd == null
                      ? null
                      : (_) => widget.onDragEnd!(),
                  onDoubleTap: widget.onRestore,
                  child: Container(
                  color: Colors.black54,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: MouseRegion(
                          cursor: widget.onDrag == null
                              ? MouseCursor.defer
                              : SystemMouseCursors.move,
                          child: Text(
                          widget.video.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        ),
                      ),
                      IconButton(
                        constraints: const BoxConstraints(),
                        padding: const EdgeInsets.all(4),
                        icon: const Icon(Icons.open_in_full,
                            color: Colors.white, size: 14),
                        tooltip: 'Restore Full Player',
                        onPressed: widget.onRestore,
                      ),
                      IconButton(
                        constraints: const BoxConstraints(),
                        padding: const EdgeInsets.all(4),
                        icon: const Icon(Icons.close,
                            color: Colors.white, size: 14),
                        tooltip: 'Close PiP',
                        onPressed: widget.onClose,
                      ),
                    ],
                  ),
                ),
                ),
              ),
              // Bottom Controls — seek bar + time labels + skip buttons
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  color: Colors.black54,
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Seek bar — thumb frozen during drag so it doesn't jump
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 2,
                          activeTrackColor: kPrimaryColor,
                          inactiveTrackColor: Colors.white24,
                          thumbColor: kPrimaryColor,
                          thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 4),
                          overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 10),
                        ),
                        child: SizedBox(
                          height: 22,
                          child: Slider(
                            value:
                                _isDragging ? _dragFraction : _fraction,
                            onChangeStart: (_) =>
                                setState(() => _isDragging = true),
                            onChanged: (v) =>
                                setState(() => _dragFraction = v),
                            onChangeEnd: (v) {
                              setState(() {
                                _isDragging = false;
                                _fraction = v;
                              });
                              if (_duration.inMilliseconds > 0) {
                                widget.player.seek(Duration(
                                  milliseconds:
                                      (v * _duration.inMilliseconds)
                                          .round(),
                                ));
                              }
                            },
                          ),
                        ),
                      ),
                      // Controls row: position | skip-back | play/pause | skip-fwd | duration
                      Row(
                        children: [
                          Text(
                            _pipFmt(_currentPos),
                            style: const TextStyle(
                                color: Colors.white60, fontSize: 9),
                          ),
                          const Spacer(),
                          IconButton(
                            constraints: const BoxConstraints(),
                            padding: const EdgeInsets.all(2),
                            icon: const Icon(Icons.replay_10,
                                color: Colors.white, size: 15),
                            tooltip: '−10 s',
                            onPressed: () {
                              final to = _currentPos -
                                  const Duration(seconds: 10);
                              widget.player.seek(to.isNegative
                                  ? Duration.zero
                                  : to);
                            },
                          ),
                          IconButton(
                            constraints: const BoxConstraints(),
                            padding: const EdgeInsets.all(2),
                            icon: Icon(
                              _isPlaying
                                  ? Icons.pause
                                  : Icons.play_arrow,
                              color: Colors.white,
                              size: 18,
                            ),
                            onPressed: () =>
                                widget.player.playOrPause(),
                          ),
                          IconButton(
                            constraints: const BoxConstraints(),
                            padding: const EdgeInsets.all(2),
                            icon: const Icon(Icons.forward_10,
                                color: Colors.white, size: 15),
                            tooltip: '+10 s',
                            onPressed: () => widget.player.seek(
                                _currentPos +
                                    const Duration(seconds: 10)),
                          ),
                          const Spacer(),
                          Text(
                            _pipFmt(_duration),
                            style: const TextStyle(
                                color: Colors.white60, fontSize: 9),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Fills the entire (shrunken, always-on-top) OS window when in window-PiP
/// mode. Dragging the video moves the window; hovering reveals restore/close
/// and a play/pause toggle.
class _WindowPiP extends StatefulWidget {
  const _WindowPiP({
    required this.video,
    required this.player,
    required this.videoController,
    required this.onRestore,
    required this.onClose,
  });

  final VideoItem video;
  final Player player;
  final VideoController videoController;
  final VoidCallback onRestore;
  final VoidCallback onClose;

  @override
  State<_WindowPiP> createState() => _WindowPiPState();
}

class _WindowPiPState extends State<_WindowPiP> {
  bool _hovered = false;
  bool _isPlaying = false;
  double _fraction = 0.0;
  Duration _currentPos = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isDragging = false;
  double _dragFraction = 0.0;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;

  @override
  void initState() {
    super.initState();
    _isPlaying = widget.player.state.playing;
    _duration = widget.player.state.duration;
    _playingSub = widget.player.stream.playing.listen((playing) {
      if (mounted) setState(() => _isPlaying = playing);
    });
    _durationSub = widget.player.stream.duration.listen((dur) {
      if (mounted) setState(() => _duration = dur);
    });
    _positionSub = widget.player.stream.position.listen((pos) {
      if (mounted && !_isDragging) {
        setState(() {
          _currentPos = pos;
          if (_duration.inMilliseconds > 0) {
            _fraction = (pos.inMilliseconds / _duration.inMilliseconds)
                .clamp(0.0, 1.0);
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _playingSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      child: MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Dragging the video body moves the OS window; double-clicking it
          // restores the full player (a large, easy-to-hit restore target).
          DragToMoveArea(
            child: GestureDetector(
              onDoubleTap: widget.onRestore,
              child: Video(
                controller: widget.videoController,
                fill: Colors.black,
                controls: NoVideoControls,
              ),
            ),
          ),
          if (_hovered) ...[
            IgnorePointer(child: Container(color: Colors.black26)),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                color: Colors.black54,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  children: [
                    // ViStream logo doubles as a restore button.
                    IconButton(
                      constraints: const BoxConstraints(),
                      padding: const EdgeInsets.all(4),
                      icon: const Icon(Icons.play_circle_filled,
                          color: kPrimaryColor, size: 16),
                      tooltip: 'Restore full player',
                      onPressed: widget.onRestore,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        widget.video.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    IconButton(
                      constraints: const BoxConstraints(),
                      padding: const EdgeInsets.all(4),
                      icon: const Icon(Icons.open_in_full,
                          color: Colors.white, size: 14),
                      tooltip: 'Restore window',
                      onPressed: widget.onRestore,
                    ),
                    IconButton(
                      constraints: const BoxConstraints(),
                      padding: const EdgeInsets.all(4),
                      icon: const Icon(Icons.close, color: Colors.white, size: 14),
                      tooltip: 'Close',
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Container(
                color: Colors.black54,
                padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Seek bar
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 2,
                        activeTrackColor: kPrimaryColor,
                        inactiveTrackColor: Colors.white24,
                        thumbColor: kPrimaryColor,
                        thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 4),
                        overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 10),
                      ),
                      child: SizedBox(
                        height: 22,
                        child: Slider(
                          value: _isDragging ? _dragFraction : _fraction,
                          onChangeStart: (_) =>
                              setState(() => _isDragging = true),
                          onChanged: (v) =>
                              setState(() => _dragFraction = v),
                          onChangeEnd: (v) {
                            setState(() {
                              _isDragging = false;
                              _fraction = v;
                            });
                            if (_duration.inMilliseconds > 0) {
                              widget.player.seek(Duration(
                                milliseconds:
                                    (v * _duration.inMilliseconds).round(),
                              ));
                            }
                          },
                        ),
                      ),
                    ),
                    // Controls row
                    Row(
                      children: [
                        Text(
                          _pipFmt(_currentPos),
                          style: const TextStyle(
                              color: Colors.white60, fontSize: 9),
                        ),
                        const Spacer(),
                        IconButton(
                          constraints: const BoxConstraints(),
                          padding: const EdgeInsets.all(2),
                          icon: const Icon(Icons.replay_10,
                              color: Colors.white, size: 15),
                          tooltip: '−10 s',
                          onPressed: () {
                            final to =
                                _currentPos - const Duration(seconds: 10);
                            widget.player
                                .seek(to.isNegative ? Duration.zero : to);
                          },
                        ),
                        IconButton(
                          constraints: const BoxConstraints(),
                          padding: const EdgeInsets.all(2),
                          icon: Icon(
                            _isPlaying ? Icons.pause : Icons.play_arrow,
                            color: Colors.white,
                            size: 18,
                          ),
                          tooltip: _isPlaying ? 'Pause' : 'Play',
                          onPressed: () => widget.player.playOrPause(),
                        ),
                        IconButton(
                          constraints: const BoxConstraints(),
                          padding: const EdgeInsets.all(2),
                          icon: const Icon(Icons.forward_10,
                              color: Colors.white, size: 15),
                          tooltip: '+10 s',
                          onPressed: () => widget.player.seek(
                              _currentPos + const Duration(seconds: 10)),
                        ),
                        const Spacer(),
                        Text(
                          _pipFmt(_duration),
                          style: const TextStyle(
                              color: Colors.white60, fontSize: 9),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    ),
    );
  }
}
