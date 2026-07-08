import 'package:flutter/material.dart';

import '../services/thumbnail_service.dart';
import '../services/ytdlp_service.dart';
import 'local_library_panel.dart';
import 'screen_shared.dart';
import 'screen_widgets.dart';

enum HomeSection { localStorage, onlineUrl }

/// Central dashboard for accessing local videos and online video streams.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.onNavigate,
    required this.scanService,
    this.thumbnailService,
    this.recentVideos = const [],
    this.continueWatching = const [],
    this.onVideoSelected,
    this.onLibraryVideoSelected,
    this.onContinueWatchingPlay,
    this.onAddToFavorites,
    this.onAddToWatchLater,
    this.onPlaylistUrl,
    this.onVideoMetadataResolved,
    this.onRefresh,
    this.initialSection = HomeSection.localStorage,
    this.onSectionChanged,
  });

  final ValueChanged<int> onNavigate;
  final LocalVideoScanService scanService;
  final ThumbnailService? thumbnailService;
  final List<VideoItem> recentVideos;
  final List<VideoItem> continueWatching;
  final ValueChanged<VideoItem>? onVideoSelected;

  /// Plays a library video as part of the current library list, so the player's
  /// Next/Previous can walk the grid. Falls back to [onVideoSelected] if null.
  final void Function(List<VideoItem> queue, VideoItem video)?
      onLibraryVideoSelected;

  /// Plays a Continue Watching item. The bool is the user's Start Over choice
  /// (true = restart from 0, false = resume). Falls back to [onVideoSelected].
  final void Function(VideoItem video, bool startOver)? onContinueWatchingPlay;
  final ValueChanged<VideoItem>? onAddToFavorites;
  final ValueChanged<VideoItem>? onAddToWatchLater;

  /// Called when the pasted URL is a YouTube playlist (`list=…`). The host
  /// imports the playlist, plays the first video, and shows the player sidebar.
  final ValueChanged<String>? onPlaylistUrl;

  /// Reports an enriched [VideoItem] (real title/thumbnail) for a URL that was
  /// already played with a placeholder name, so the host can update it in place.
  final ValueChanged<VideoItem>? onVideoMetadataResolved;

  /// Reloads the home data (wired to the header refresh button).
  final VoidCallback? onRefresh;
  final HomeSection initialSection;
  final ValueChanged<HomeSection>? onSectionChanged;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  late HomeSection _currentSection;
  UrlValidationState _urlState = UrlValidationState.empty;
  final _urlController = TextEditingController();
  late AnimationController _sectionAnim;
  late Animation<double> _fadeAnim;

  @override
  void initState() {
    super.initState();
    _currentSection = widget.initialSection;
    _sectionAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _fadeAnim = CurvedAnimation(parent: _sectionAnim, curve: Curves.easeOut);
    _sectionAnim.forward();
  }

  @override
  void dispose() {
    _urlController.dispose();
    _sectionAnim.dispose();
    super.dispose();
  }

  void _switchSection(HomeSection section) {
    if (section == _currentSection) return;
    _sectionAnim.reverse().then((_) {
      setState(() => _currentSection = section);
      _sectionAnim.forward();
      widget.onSectionChanged?.call(section);
    });
  }

  void _validateUrl(String value) {
    setState(() {
      if (value.isEmpty) {
        _urlState = UrlValidationState.empty;
      } else if (_isValidUrl(value)) {
        _urlState = UrlValidationState.ready;
      } else {
        _urlState = UrlValidationState.invalid;
      }
    });
  }

  bool _isValidUrl(String url) {
    final patterns = [
      RegExp(r'^https?://(www\.)?(youtube\.com|youtu\.be)'),
      RegExp(r'^https?://(www\.)?instagram\.com'),
      RegExp(r'^https?://(www\.)?facebook\.com'),
      RegExp(r'^https?://(www\.)?vimeo\.com'),
      RegExp(r'^https?://(www\.)?dailymotion\.com'),
      RegExp(r'\.m3u8'),
      RegExp(r'\.mp4'),
      RegExp(r'^https?://'),
    ];
    if (!patterns.any((p) => p.hasMatch(url))) return false;

    // Block unsupported YouTube content (channels, @handles, profile/search
    // pages) up front so it never reaches metadata/stream extraction or the
    // player (Task 6). Reuses the shared classifier in YtDlpService.
    if (YtDlpService.unsupportedReason(url) != null) return false;

    // Playlist URLs are always valid (list= is orthogonal to video ID).
    if (isPlaylistUrl(url)) return true;

    // For YouTube single-video links only, the 11-char video ID must be complete.
    // Other platforms (Instagram, Vimeo, etc.) don't have the same strict ID format.
    final isYouTube = url.contains('youtube.com') || url.contains('youtu.be');
    if (isYouTube) {
      final id = _youtubeVideoId(url);
      if (id != null && id.length != 11) return false; // Reject truncated YouTube IDs
    }

    return true;
  }

  /// Extracts the YouTube video ID from a watch / youtu.be / shorts / embed URL,
  /// or null if [url] is not a single YouTube video link.
  static String? _youtubeVideoId(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    final host = uri.host.replaceFirst('www.', '');
    if (host == 'youtu.be') {
      return uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null;
    }
    if (host == 'youtube.com' || host == 'm.youtube.com') {
      final v = uri.queryParameters['v'];
      if (v != null && v.isNotEmpty) return v;
      // /shorts/<id> or /embed/<id>
      if (uri.pathSegments.length >= 2 &&
          (uri.pathSegments.first == 'shorts' ||
              uri.pathSegments.first == 'embed')) {
        return uri.pathSegments[1];
      }
    }
    return null;
  }

  String _deriveName(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return 'Online Video';
    var name = uri.host.isNotEmpty ? uri.host : 'Online Video';
    if (uri.pathSegments.isNotEmpty && uri.pathSegments.last.isNotEmpty) {
      name += ' - ${uri.pathSegments.last}';
    }
    return name;
  }

  /// Builds a playable item from [url] instantly. The real title is fetched
  /// separately (see [_resolveMetadata]) so playback starts without waiting.
  ///
  /// Two things mirror the (working) playlist path: the id is the URL itself so
  /// it equals `LibraryStore.sourceKeyFor` (which keys network items on their
  /// URL) — late metadata and any DB reload then share ONE identity, so the
  /// enriched title matches and overwrites the fallback instead of being lost.
  /// And the thumbnail is derived from the YouTube video id up front, so artwork
  /// shows immediately even before/without a metadata fetch.
  VideoItem _quickUrlVideo(String url) {
    return VideoItem(
      id: url, // == LibraryStore.sourceKeyFor(this) for network items
      displayName: _deriveName(url),
      sourceType: VideoSourceType.network,
      filePath: url,
      thumbnailPath: YtDlpService.deriveYoutubeThumb(url),
    );
  }

  /// Fetches title/thumbnail/duration via a SINGLE `yt-dlp -J` call (which also
  /// primes the resolve cache, so playback needs no second process) and reports
  /// the enriched item back to the host. The id is unchanged (== url), so the
  /// host updates the now-playing video and its persisted catalog row in place.
  Future<void> _resolveMetadata(String url, VideoItem quick) async {
    if (!YtDlpService.needsResolving(url)) return;
    try {
      debugPrint('[HomeScreen] Resolving metadata for: $url');
      final start = DateTime.now();
      final info = await YtDlpService.fetchInfo(url);
      final meta = info?.metadata ??
          YtDlpMetadata(thumbnailUrl: YtDlpService.deriveYoutubeThumb(url));
      final elapsed = DateTime.now().difference(start).inSeconds;
      debugPrint('[HomeScreen] Got metadata in ${elapsed}s: title=${meta.title}, thumb=${meta.thumbnailUrl}, duration=${meta.durationSeconds}');
      // Do NOT gate on `mounted` here. Clicking Play navigates to the player and
      // unmounts this HomeScreen before fetchInfo returns (~8s), so a `mounted`
      // check would silently drop EVERY single-video result (the original bug).
      // The callback targets the persistent app state (main._updateVideoMetadata),
      // which guards on its own `mounted`, so firing it after unmount is safe.

      // Only update if at least one field is non-null.
      if (meta.title == null && meta.thumbnailUrl == null && meta.durationSeconds == null) {
        debugPrint('[HomeScreen] All metadata fields null, keeping placeholder name: ${quick.displayName}');
        return;
      }

      debugPrint('[HomeScreen] Updating video: title=${meta.title ?? "unchanged"}, thumb=${meta.thumbnailUrl != null ? "yes" : "no"}');
      widget.onVideoMetadataResolved?.call(
        VideoItem(
          id: quick.id, // == url
          displayName: (meta.title != null && meta.title!.isNotEmpty)
              ? meta.title!
              : quick.displayName,
          sourceType: VideoSourceType.network,
          filePath: url,
          thumbnailPath: meta.thumbnailUrl ?? quick.thumbnailPath,
          duration: meta.durationLabel,
          durationSeconds: meta.durationSeconds,
        ),
      );
    } catch (e) {
      debugPrint('[HomeScreen] Metadata resolve error: $e');
    }
  }

  /// True when [url] points at a YouTube playlist rather than a single video.
  /// Matches `…/playlist?list=…` and any watch URL carrying a `list=` param.
  static bool isPlaylistUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final list = uri.queryParameters['list'];
    return list != null && list.isNotEmpty;
  }

  /// Submits the pasted URL to [onReady].
  ///
  /// For playback ([awaitMetadata] false) the video is handed over instantly
  /// with a URL-derived name and enriched in the background, so the player opens
  /// without waiting on yt-dlp. For save actions like Watch Later / Favorites
  /// ([awaitMetadata] true) the title + thumbnail are fetched *first* so the
  /// stored entry is complete the moment it's added.
  Future<void> _submitUrl(
    void Function(VideoItem) onReady, {
    bool awaitMetadata = false,
  }) async {
    if (_urlState != UrlValidationState.ready) return;
    final url = _urlController.text.trim();
    // Final guard: block unsupported YouTube content (channels, @handles,
    // profile/search pages) with a clear popup before anything is resolved or
    // the player is created (Task 6).
    final unsupported = YtDlpService.unsupportedReason(url);
    if (unsupported != null) {
      _showUnsupportedDialog(unsupported);
      return;
    }
    // Playlist links route to the host's import-and-play flow (plays the first
    // video and shows the player sidebar) instead of building a single video.
    if (isPlaylistUrl(url) && widget.onPlaylistUrl != null) {
      widget.onPlaylistUrl!(url);
      return;
    }

    if (awaitMetadata && YtDlpService.needsResolving(url)) {
      // Fetch metadata before handing the item over, so the saved entry has a
      // real title + thumbnail rather than the raw URL.
      setState(() => _urlState = UrlValidationState.loading);
      try {
        final start = DateTime.now();
        final info = await YtDlpService.fetchInfo(url);
        final meta = info?.metadata ??
            YtDlpMetadata(thumbnailUrl: YtDlpService.deriveYoutubeThumb(url));
        final elapsed = DateTime.now().difference(start).inSeconds;
        if (!mounted) return;
        setState(() => _urlState = UrlValidationState.ready);

        final fallback = _quickUrlVideo(url);
        final hasTitle = meta.title != null && meta.title!.isNotEmpty;
        final hasThumbnail = meta.thumbnailUrl != null;

        if (hasTitle || hasThumbnail) {
          debugPrint('[HomeScreen] Watch Later saved with metadata (${elapsed}s): ${hasTitle ? "title" : ""}${hasThumbnail ? " thumbnail" : ""}');
        } else {
          debugPrint('[HomeScreen] Watch Later saved with fallback name (metadata empty after ${elapsed}s)');
        }

        onReady(VideoItem(
          id: fallback.id, // == url
          displayName: hasTitle ? meta.title! : fallback.displayName,
          sourceType: VideoSourceType.network,
          filePath: url,
          thumbnailPath: meta.thumbnailUrl ?? fallback.thumbnailPath,
          duration: meta.durationLabel,
          durationSeconds: meta.durationSeconds,
        ));
      } catch (e) {
        if (!mounted) return;
        setState(() => _urlState = UrlValidationState.ready);
        debugPrint('[HomeScreen] Watch Later error: $e');
        showAppSnackBar(context, 'Error saving video. $e');
        final fallback = _quickUrlVideo(url);
        onReady(fallback);
      }
      return;
    }

    // Play instantly with a URL-derived name; enrich in the background.
    final video = _quickUrlVideo(url);
    onReady(video);
    _resolveMetadata(url, video);
  }

  /// Shows a clear popup explaining why a pasted URL can't be played (Task 6).
  void _showUnsupportedDialog(String reason) {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.block_outlined),
        title: const Text('Unsupported link'),
        content: Text(reason),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  List<VideoItem> get _filteredContinueWatching {
    return widget.continueWatching.where((v) {
      if (_currentSection == HomeSection.localStorage) {
        return v.sourceType == VideoSourceType.local;
      }
      return v.sourceType != VideoSourceType.local;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredContinueWatching;

    return DesktopShell(
      selectedIndex: 0,
      onNavigate: widget.onNavigate,
      onRefresh: widget.onRefresh,
      showDefaultHeader: false,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(32, 28, 32, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _HomeHeader(),
                  const SizedBox(height: 24),
                  _HomeSectionSelector(
                    selected: _currentSection,
                    onChanged: _switchSection,
                  ),
                  const SizedBox(height: 24),
                  FadeTransition(
                    opacity: _fadeAnim,
                    child: _currentSection == HomeSection.localStorage
                        ? SizedBox(
                            height: 620,
                            child: LocalLibraryPanel(
                              scanService: widget.scanService,
                              thumbnailService: widget.thumbnailService,
                              onVideoSelected: (entry) {
                                widget.onVideoSelected?.call(
                                  VideoItem.fromLocalEntry(entry),
                                );
                              },
                              onVideoQueueSelected: (entries, entry) {
                                final queue = entries
                                    .map(VideoItem.fromLocalEntry)
                                    .toList();
                                final video = VideoItem.fromLocalEntry(entry);
                                if (widget.onLibraryVideoSelected != null) {
                                  widget.onLibraryVideoSelected!(queue, video);
                                } else {
                                  widget.onVideoSelected?.call(video);
                                }
                              },
                            ),
                          )
                        : _OnlineVideoSection(
                            urlController: _urlController,
                            urlState: _urlState,
                            onUrlChanged: _validateUrl,
                            onPlayUrl: () => _submitUrl(
                              (v) => widget.onVideoSelected?.call(v),
                            ),
                            onAddToWatchLater: () => _submitUrl((v) {
                              widget.onAddToWatchLater?.call(v);
                              showAppSnackBar(context, 'Added to Watch Later');
                            }, awaitMetadata: true),
                            onUrlSubmit: () => _submitUrl(
                              (v) => widget.onVideoSelected?.call(v),
                            ),
                          ),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
          if (filtered.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SectionHeader(
                      title: 'Continue Watching',
                      subtitle: 'Pick up where you left off',
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 330,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 16),
                        itemBuilder: (context, i) => _ContinueWatchingCard(
                          video: filtered[i],
                          thumbnailService: widget.thumbnailService,
                          onPlay: (startOver) {
                            if (widget.onContinueWatchingPlay != null) {
                              widget.onContinueWatchingPlay!(
                                  filtered[i], startOver);
                            } else {
                              widget.onVideoSelected?.call(filtered[i]);
                            }
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: 32),
                  ],
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Header
// ---------------------------------------------------------------------------
class _HomeHeader extends StatelessWidget {
  const _HomeHeader();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'ViStream',
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Manage Local and Online Videos',
          style: theme.textTheme.bodyLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Section Selector (improved over ViStream)
// ---------------------------------------------------------------------------
class _HomeSectionSelector extends StatelessWidget {
  const _HomeSectionSelector({
    required this.selected,
    required this.onChanged,
  });

  final HomeSection selected;
  final ValueChanged<HomeSection> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: theme.dividerColor.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SectionTab(
            icon: Icons.folder_copy_outlined,
            activeIcon: Icons.folder_copy,
            label: 'Local Storage',
            isSelected: selected == HomeSection.localStorage,
            onTap: () => onChanged(HomeSection.localStorage),
          ),
          const SizedBox(width: 6),
          _SectionTab(
            icon: Icons.language_outlined,
            activeIcon: Icons.language,
            label: 'Online URL',
            isSelected: selected == HomeSection.onlineUrl,
            onTap: () => onChanged(HomeSection.onlineUrl),
          ),
        ],
      ),
    );
  }
}

class _SectionTab extends StatefulWidget {
  const _SectionTab({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  State<_SectionTab> createState() => _SectionTabState();
}

class _SectionTabState extends State<_SectionTab> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sel = widget.isSelected;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 11),
          decoration: BoxDecoration(
            color: sel
                ? kPrimaryColor
                : _hovered
                    ? theme.colorScheme.onSurface.withValues(alpha: 0.07)
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            boxShadow: sel
                ? [
                    BoxShadow(
                      color: kPrimaryColor.withValues(alpha: 0.28),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: Icon(
                  sel ? widget.activeIcon : widget.icon,
                  key: ValueKey(sel),
                  size: 19,
                  color: sel
                      ? Colors.white
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                widget.label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: sel
                      ? Colors.white
                      : theme.colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Online Video Section
// ---------------------------------------------------------------------------

/// Supported platforms shown as chips under the URL field.
// Only the major sources are shown to keep the section clean (Task 21). Other
// platforms (Vimeo, Dailymotion, TikTok, etc.) still work via the URL field —
// they're just not advertised as chips.
const _kPlatforms = [
  _PlatformChip(label: 'YouTube', icon: Icons.play_circle_outline),
  _PlatformChip(label: 'Instagram', icon: Icons.camera_alt_outlined),
  _PlatformChip(label: 'Facebook', icon: Icons.facebook_outlined),
  _PlatformChip(label: 'Open URL', icon: Icons.link),
];

class _PlatformChip {
  const _PlatformChip({required this.label, required this.icon});
  final String label;
  final IconData icon;
}

class _OnlineVideoSection extends StatelessWidget {
  const _OnlineVideoSection({
    required this.urlController,
    required this.urlState,
    required this.onUrlChanged,
    required this.onPlayUrl,
    required this.onAddToWatchLater,
    required this.onUrlSubmit,
  });

  final TextEditingController urlController;
  final UrlValidationState urlState;
  final ValueChanged<String> onUrlChanged;
  final VoidCallback onPlayUrl;
  final VoidCallback onAddToWatchLater;
  final VoidCallback onUrlSubmit;

  Color? get _borderColor {
    switch (urlState) {
      case UrlValidationState.invalid:
        return Colors.red;
      case UrlValidationState.ready:
        return Colors.green;
      default:
        return null;
    }
  }

  String get _helperText {
    switch (urlState) {
      case UrlValidationState.empty:
        return 'Paste a video link from YouTube, Instagram, Facebook, Vimeo, or any direct URL';
      case UrlValidationState.invalid:
        return 'Invalid URL — please enter a supported video link';
      case UrlValidationState.loading:
        return 'Fetching video info…';
      case UrlValidationState.ready:
        return 'URL is valid and ready to play';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isLoading = urlState == UrlValidationState.loading;
    final isReady = urlState == UrlValidationState.ready;
    final isInvalid = urlState == UrlValidationState.invalid;

    return DesktopCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // --- Card header ---
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: kPrimaryColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.language, color: kPrimaryColor, size: 20),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Online Video',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    'Stream from any supported platform',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),

          const SizedBox(height: 20),

          // --- URL input row ---
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: TextField(
                  controller: urlController,
                  onChanged: onUrlChanged,
                  onSubmitted: (_) => onUrlSubmit(),
                  decoration: InputDecoration(
                    hintText: 'Paste video URL here…',
                    prefixIcon: Icon(
                      Icons.link,
                      color: isReady
                          ? Colors.green
                          : isInvalid
                              ? Colors.red
                              : theme.colorScheme.onSurfaceVariant,
                      size: 20,
                    ),
                    filled: true,
                    fillColor: theme.colorScheme.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(
                        color: _borderColor ??
                            theme.dividerColor.withValues(alpha: 0.5),
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(
                        color: _borderColor ?? kPrimaryColor,
                        width: 2,
                      ),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 14),
                    suffixIcon: isLoading
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2.5),
                            ),
                          )
                        : isReady
                            ? const Icon(Icons.check_circle,
                                color: Colors.green, size: 20)
                            : isInvalid
                                ? Icon(Icons.cancel,
                                    color: theme.colorScheme.error, size: 20)
                                : null,
                  ),
                ),
              ),
              const SizedBox(width: 10),

              // Play button
              AnimatedOpacity(
                opacity: isReady ? 1.0 : 0.45,
                duration: const Duration(milliseconds: 200),
                child: FilledButton.icon(
                  onPressed: isReady ? onPlayUrl : null,
                  icon: const Icon(Icons.play_arrow_rounded, size: 20),
                  label: const Text('Play'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 15),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),

              // Watch Later button
              AnimatedOpacity(
                opacity: isReady ? 1.0 : 0.45,
                duration: const Duration(milliseconds: 200),
                child: OutlinedButton.icon(
                  onPressed: isReady ? onAddToWatchLater : null,
                  icon: const Icon(Icons.watch_later_outlined, size: 18),
                  label: const Text('Watch Later'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 15),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 8),

          // --- Helper text ---
          AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 200),
            style: theme.textTheme.bodySmall!.copyWith(
              color: isInvalid
                  ? theme.colorScheme.error
                  : isReady
                      ? Colors.green.shade700
                      : theme.colorScheme.onSurfaceVariant,
            ),
            child: Text(_helperText),
          ),

          const SizedBox(height: 20),

          // --- Divider ---
          Row(
            children: [
              const Expanded(child: Divider()),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'Supported Platforms',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              const Expanded(child: Divider()),
            ],
          ),

          const SizedBox(height: 14),

          // --- Platform chips ---
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _kPlatforms.map((p) => _PlatformBadge(chip: p)).toList(),
          ),
        ],
      ),
    );
  }
}

class _PlatformBadge extends StatelessWidget {
  const _PlatformBadge({required this.chip});
  final _PlatformChip chip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: theme.dividerColor.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(chip.icon, size: 14,
              color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(
            chip.label,
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w500,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Continue Watching Card
// ---------------------------------------------------------------------------
class _ContinueWatchingCard extends StatefulWidget {
  const _ContinueWatchingCard({
    required this.video,
    this.thumbnailService,
    this.onPlay,
  });

  final VideoItem video;
  final ThumbnailService? thumbnailService;
  /// Called when the user chooses to play. The bool is the Start Over choice
  /// (true = restart from 0, false = resume from last position).
  final ValueChanged<bool>? onPlay;

  @override
  State<_ContinueWatchingCard> createState() => _ContinueWatchingCardState();
}

class _ContinueWatchingCardState extends State<_ContinueWatchingCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final video = widget.video;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 260,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: _hovered
                ? kPrimaryColor.withValues(alpha: 0.5)
                : theme.dividerColor.withValues(alpha: 0.3),
          ),
          boxShadow: _hovered
              ? [
                  BoxShadow(
                    color: kPrimaryColor.withValues(alpha: 0.08),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            VideoFilePreview(
              fileName: video.fileName,
              thumbnailPath: video.thumbnailPath,
              videoPath: video.filePath,
              thumbnailService: widget.thumbnailService,
              progress: video.progress,
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      video.displayName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (video.sourceType == VideoSourceType.local) ...[
                      if (video.duration != null)
                        _MetaRow(Icons.schedule_outlined, video.duration!),
                      if (video.resolution != null)
                        _MetaRow(Icons.aspect_ratio_outlined, video.resolution!),
                      if (video.fileSizeBytes != null)
                        _MetaRow(Icons.sd_storage_outlined,
                            formatBytes(video.fileSizeBytes!)),
                      if (video.lastModified != null)
                        _MetaRow(Icons.calendar_today_outlined,
                            formatLastModified(video.lastModified!)),
                    ] else ...[
                      if (video.lastWatched != null)
                        // Live-updating so "5 min ago" doesn't freeze on screen.
                        RelativeTimeWidget(
                          dateTime: video.lastWatched!,
                          prefix: 'Watched',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      const Spacer(),
                      SourceBadge(sourceType: video.sourceType),
                    ],
                    const Spacer(),
                    FilledButton.icon(
                      onPressed: () async {
                        final resume = await showResumeDialog(
                          context,
                          message: 'Resume from last position?',
                        );
                        // true = Resume, false = Start Over, null = dismissed.
                        // Play on both choices; only the start position differs.
                        if (resume != null) widget.onPlay?.call(resume == false);
                      },
                      icon: const Icon(Icons.play_arrow, size: 18),
                      label: const Text('Continue Watching'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(double.infinity, 36),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow(this.icon, this.text);
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Row(
        children: [
          Icon(icon, size: 12,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6)),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
