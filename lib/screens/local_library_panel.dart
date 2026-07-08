import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../services/thumbnail_service.dart';
import 'playlists_screen.dart' show showBulkAddToPlaylistDialog;
import 'screen_shared.dart';
import 'screen_widgets.dart';

/// Local video library panel backed by [LocalVideoScanService].
///
/// Shows a flat grid of all discovered video files — no folder hierarchy.
/// Uses lazy loading to support millions of files.
class LocalLibraryPanel extends StatefulWidget {
  const LocalLibraryPanel({
    super.key,
    required this.scanService,
    this.thumbnailService,
    this.onVideoSelected,
    this.onVideoQueueSelected,
  });

  final LocalVideoScanService scanService;
  final ThumbnailService? thumbnailService;
  final ValueChanged<LocalVideoEntry>? onVideoSelected;

  /// Like [onVideoSelected] but also hands over the full visible list so the
  /// player can build a Next/Previous queue from the library grid.
  final void Function(List<LocalVideoEntry> visible, LocalVideoEntry video)?
      onVideoQueueSelected;

  @override
  State<LocalLibraryPanel> createState() => _LocalLibraryPanelState();
}

class _LocalLibraryPanelState extends State<LocalLibraryPanel> {
  LibraryScanStats _stats = const LibraryScanStats.empty();
  StreamSubscription<LibraryScanStats>? _statsSubscription;
  StreamSubscription<void>? _videosUpdatedSubscription;
  Timer? _enrichRefreshDebounce;

  final _searchController = TextEditingController();
  final _scrollController = ScrollController();

  List<LocalVideoEntry> _visibleVideos = [];
  int _videoTotalCount = 0;
  bool _videoHasMore = false;
  bool _loadingVideos = false;
  bool _loadingSearch = false;
  bool _initialLoading = true;
  String _searchQuery = '';
  Timer? _searchDebounce;
  List<StorageDrive> _drives = [];
  String? _selectedDrive;

  // Multi-select ("add a group to a playlist") state.
  bool _selectionMode = false;
  final Set<String> _selectedPaths = {};

  @override
  void initState() {
    super.initState();
    _statsSubscription = widget.scanService.statsStream.listen((stats) {
      if (mounted) {
        final wasScanningNowDone = _stats.isScanning && !stats.isScanning;
        setState(() => _stats = stats);
        // Auto-refresh video list when scan completes
        if (wasScanningNowDone) {
          _loadVideos(reset: true);
        }
      }
    });
    // Reload the visible cards when metadata enrichment finishes probing
    // videos, so duration/resolution show up. Debounced because enrichment
    // emits per-folder.
    _videosUpdatedSubscription = widget.scanService.videosUpdated.listen((_) {
      _enrichRefreshDebounce?.cancel();
      _enrichRefreshDebounce = Timer(const Duration(milliseconds: 400), () {
        if (mounted && !_loadingVideos) _refreshMetadataInPlace();
      });
    });
    _scrollController.addListener(_onScroll);
    _startInitialScan();
    _loadDrives();
    // Drive polling disabled for stability (Task 12 disabled)
  }

  Future<void> _loadDrives() async {
    final drives = await widget.scanService.getDrives();
    if (mounted) {
      setState(() {
        _drives = drives;
      });
    }
  }

  @override
  void dispose() {
    _statsSubscription?.cancel();
    _videosUpdatedSubscription?.cancel();
    _enrichRefreshDebounce?.cancel();
    _searchDebounce?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _startInitialScan() async {
    setState(() => _initialLoading = true);
    // Scan only user media folders — not the entire filesystem
    await widget.scanService.getDrives();
    await widget.scanService.scanDefaultLocations();
    await _loadDrives();
    if (mounted) {
      setState(() => _initialLoading = false);
      await _loadVideos(reset: true);
    }
  }

  Future<void> _scanVideos() async {
    if (_stats.isScanning) return;
    await widget.scanService.scanDefaultLocations();
  }

  /// Selects a drive filter. External/removable drives aren't part of the
  /// default scan, so if the chosen drive has nothing indexed yet, scan it
  /// on-demand. Selecting "All Drives" passes null.
  Future<void> _onDriveSelected(String? driveLetter) async {
    setState(() {
      _selectedDrive = driveLetter;
      // The video grid underneath a selection is about to change entirely —
      // stale paths would otherwise sit in _selectedPaths, invisible and
      // silently included if the user later hits "Add to Playlist".
      _selectedPaths.clear();
    });
    await _loadVideos(reset: true);
    if (driveLetter == null || _stats.isScanning) return;
    if (_videoTotalCount > 0) return; // already have this drive's videos

    StorageDrive? drive;
    for (final d in _drives) {
      if (d.name == driveLetter) {
        drive = d;
        break;
      }
    }
    if (drive == null) return;
    // Validate the drive is actually present before scanning (it may have been
    // unplugged since detection).
    if (!Directory(drive.rootPath).existsSync()) {
      if (mounted) {
        showAppSnackBar(context, 'Drive $driveLetter is not available');
      }
      return;
    }
    await widget.scanService.scanFolder(drive.rootPath);
  }

  Future<void> _scanAllDrives() async {
    if (_stats.isScanning) return;

    // Cheap refresh first: re-detect drives (so one connected after launch
    // shows up) and re-scan the default locations.
    await widget.scanService.refreshScan();
    await _loadDrives();
    await widget.scanService.scanDefaultLocations();
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Scan All Drives?'),
        content: const Text(
          'This will scan every drive on your computer, which can take a '
          'long time and may find many files.\n\n'
          'For most users, scanning your Videos and Downloads folders is enough.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Scan All Drives'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await widget.scanService.scanAllDrives();
    }
  }

  void _toggleSelectionMode() {
    setState(() {
      _selectionMode = !_selectionMode;
      _selectedPaths.clear();
    });
  }

  void _toggleVideoSelected(LocalVideoEntry video) {
    setState(() {
      if (!_selectedPaths.remove(video.filePath)) {
        _selectedPaths.add(video.filePath);
      }
    });
  }

  /// Selects (or deselects, if all are already selected) every video
  /// currently loaded in the grid — not the full library if more pages
  /// haven't loaded yet, since only what's visible can be added.
  void _selectAllVisible() {
    setState(() {
      final allSelected = _visibleVideos.isNotEmpty &&
          _visibleVideos.every((v) => _selectedPaths.contains(v.filePath));
      if (allSelected) {
        _selectedPaths.clear();
      } else {
        _selectedPaths.addAll(_visibleVideos.map((v) => v.filePath));
      }
    });
  }

  Future<void> _addSelectedToPlaylist() async {
    final refs = _visibleVideos
        .where((v) => _selectedPaths.contains(v.filePath))
        .map((v) => (
              sourceKey: v.filePath,
              title: v.displayName,
              thumbnail: v.thumbnailPath,
            ))
        .toList();
    if (refs.isEmpty) return;
    await showBulkAddToPlaylistDialog(context, videos: refs);
    if (mounted) _toggleSelectionMode();
  }

  void _onScroll() {
    if (!_videoHasMore || _loadingVideos) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 300) {
      _loadMoreVideos();
    }
  }

  void _onSearchChanged(String query) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      setState(() {
        _searchQuery = query.trim();
        _loadingSearch = query.trim().isNotEmpty;
        // Same reasoning as _onDriveSelected — the grid is about to change.
        _selectedPaths.clear();
      });
      _loadVideos(reset: true);
    });
  }

  Future<void> _loadVideos({required bool reset}) async {
    if (_loadingVideos && !reset) return;
    setState(() => _loadingVideos = true);

    try {
      final PagedResult<LocalVideoEntry> result;

      if (_searchQuery.isNotEmpty) {
        result = await widget.scanService.searchVideos(
          _searchQuery,
          offset: 0,
          limit: kLibraryPageSize,
          driveFilter: _selectedDrive,
        );
      } else {
        result = await widget.scanService.getAllVideos(
          offset: 0,
          limit: kLibraryPageSize,
          driveFilter: _selectedDrive,
        );
      }

      if (!mounted) return;
      setState(() {
        _visibleVideos = result.items;
        _videoTotalCount = result.totalCount;
        _videoHasMore = result.hasMore;
        _loadingVideos = false;
        _loadingSearch = false;
      });

      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingVideos = false;
          _loadingSearch = false;
        });
      }
    }
  }

  /// Re-fetches the currently loaded window of videos (without resetting scroll)
  /// so enriched duration/resolution appear in place.
  Future<void> _refreshMetadataInPlace() async {
    if (_visibleVideos.isEmpty) return;
    final count = _visibleVideos.length;
    try {
      final result = _searchQuery.isNotEmpty
          ? await widget.scanService.searchVideos(
              _searchQuery,
              offset: 0,
              limit: count,
              driveFilter: _selectedDrive,
            )
          : await widget.scanService.getAllVideos(
              offset: 0,
              limit: count,
              driveFilter: _selectedDrive,
            );
      if (!mounted) return;
      setState(() {
        _visibleVideos = result.items;
        _videoTotalCount = result.totalCount;
        _videoHasMore = result.hasMore;
      });
    } catch (_) {
      // Ignore refresh errors — cards keep their current data.
    }
  }

  Future<void> _loadMoreVideos() async {
    if (_loadingVideos) return;
    setState(() => _loadingVideos = true);

    try {
      final PagedResult<LocalVideoEntry> result;

      if (_searchQuery.isNotEmpty) {
        result = await widget.scanService.searchVideos(
          _searchQuery,
          offset: _visibleVideos.length,
          limit: kLibraryPageSize,
          driveFilter: _selectedDrive,
        );
      } else {
        result = await widget.scanService.getAllVideos(
          offset: _visibleVideos.length,
          limit: kLibraryPageSize,
          driveFilter: _selectedDrive,
        );
      }

      if (!mounted) return;
      setState(() {
        _visibleVideos = [..._visibleVideos, ...result.items];
        _videoTotalCount = result.totalCount;
        _videoHasMore = result.hasMore;
        _loadingVideos = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingVideos = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return DesktopCard(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          _LibraryHeader(
            stats: _stats,
            isScanning: _stats.isScanning || _initialLoading,
            onScanAllDrives: _scanAllDrives,
            selectionMode: _selectionMode,
            onToggleSelectionMode: _toggleSelectionMode,
          ),
          const SizedBox(height: 20),

          if (_selectionMode)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: _SelectionBar(
                selectedCount: _selectedPaths.length,
                visibleCount: _visibleVideos.length,
                hasMore: _videoHasMore,
                onAddToPlaylist:
                    _selectedPaths.isEmpty ? null : _addSelectedToPlaylist,
                onSelectAllVisible:
                    _visibleVideos.isEmpty ? null : _selectAllVisible,
                onCancel: _toggleSelectionMode,
              ),
            ),

          // Stats Row
          _LibraryStatsRow(stats: _stats),
          const SizedBox(height: 20),

          // Search Bar
          TextField(
            controller: _searchController,
            onChanged: _onSearchChanged,
            decoration: InputDecoration(
              hintText: 'Search videos by name...',
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: _loadingSearch
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : _searchQuery.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            _onSearchChanged('');
                          },
                        )
                      : null,
              filled: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 8),

          // Drives Row
          if (_drives.isNotEmpty) ...[
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  ChoiceChip(
                    avatar: const Icon(Icons.storage, size: 16),
                    label: const Text('All Drives'),
                    selected: _selectedDrive == null,
                    onSelected: (_) => _onDriveSelected(null),
                    selectedColor: kPrimaryColor.withValues(alpha: 0.15),
                    labelStyle: TextStyle(
                      fontWeight: _selectedDrive == null ? FontWeight.bold : FontWeight.normal,
                      color: _selectedDrive == null ? kPrimaryColor : null,
                    ),
                  ),
                  const SizedBox(width: 8),
                  ..._drives.map((drive) {
                    final driveLetter = drive.name;
                    final isSelected = _selectedDrive == driveLetter;
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        avatar: const Icon(Icons.storage, size: 16),
                        label: Text('Drive $driveLetter'),
                        selected: isSelected,
                        onSelected: (_) =>
                            _onDriveSelected(isSelected ? null : driveLetter),
                        selectedColor: kPrimaryColor.withValues(alpha: 0.15),
                        labelStyle: TextStyle(
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                          color: isSelected ? kPrimaryColor : null,
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          // Result count
          if (_videoTotalCount > 0 || _searchQuery.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                _searchQuery.isNotEmpty
                    ? '$_videoTotalCount results for "$_searchQuery"'
                    : '$_videoTotalCount videos discovered',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),

          // Video Grid
          Expanded(
            child: _buildVideoArea(theme),
          ),
        ],
      ),
    );
  }

  Widget _buildVideoArea(ThemeData theme) {
    // Initial loading / scanning state
    if (_initialLoading && _visibleVideos.isEmpty) {
      return _ScanningState(stats: _stats);
    }

    // Loading first page
    if (_loadingVideos && _visibleVideos.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    // Empty state
    if (_visibleVideos.isEmpty) {
      if (_searchQuery.isNotEmpty) {
        return _EmptySearchState(query: _searchQuery);
      }
      return _EmptyLibraryState(onScanVideos: _scanVideos);
    }

    // Video Grid
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final crossAxisCount = width > 1200
            ? 5
            : width > 900
                ? 4
                : width > 600
                    ? 3
                    : 2;

        return GridView.builder(
          controller: _scrollController,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisSpacing: 14,
            crossAxisSpacing: 14,
            childAspectRatio: 0.62,
          ),
          itemCount: _visibleVideos.length + (_videoHasMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= _visibleVideos.length) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: CircularProgressIndicator(),
                ),
              );
            }

            final video = _visibleVideos[index];
            return _VideoCard(
              video: video,
              thumbnailService: widget.thumbnailService,
              selectionMode: _selectionMode,
              selected: _selectedPaths.contains(video.filePath),
              onTap: () {
                if (_selectionMode) {
                  _toggleVideoSelected(video);
                } else if (widget.onVideoQueueSelected != null) {
                  widget.onVideoQueueSelected!(_visibleVideos, video);
                } else {
                  widget.onVideoSelected?.call(video);
                }
              },
            );
          },
        );
      },
    );
  }
}

// =============================================================================
// Header
// =============================================================================

class _LibraryHeader extends StatelessWidget {
  const _LibraryHeader({
    required this.stats,
    required this.isScanning,
    required this.onScanAllDrives,
    required this.selectionMode,
    required this.onToggleSelectionMode,
  });

  final LibraryScanStats stats;
  final bool isScanning;
  final VoidCallback onScanAllDrives;
  final bool selectionMode;
  final VoidCallback onToggleSelectionMode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.video_library_outlined, color: kPrimaryColor),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Local Video Library',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    'Scans Videos and Downloads',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: onToggleSelectionMode,
              icon: Icon(
                selectionMode ? Icons.close : Icons.checklist_outlined,
                size: 18,
              ),
              label: Text(selectionMode ? 'Cancel Select' : 'Select'),
            ),
            FilledButton.icon(
              onPressed: isScanning ? null : onScanAllDrives,
              icon: isScanning
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.sync),
              label: Text(isScanning ? 'Scanning...' : 'Scan all drives'),
            ),
          ],
        ),
      ],
    );
  }
}

/// Bottom bar shown while multi-select is active, letting the user add the
/// selected videos to a playlist as a group in one action.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.selectedCount,
    required this.visibleCount,
    required this.hasMore,
    required this.onAddToPlaylist,
    required this.onSelectAllVisible,
    required this.onCancel,
  });

  final int selectedCount;
  final int visibleCount;
  final bool hasMore;
  final VoidCallback? onAddToPlaylist;
  final VoidCallback? onSelectAllVisible;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final allVisibleSelected = visibleCount > 0 && selectedCount >= visibleCount;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: kPrimaryColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: kPrimaryColor.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$selectedCount video${selectedCount == 1 ? '' : 's'} selected',
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: onSelectAllVisible,
                child: Text(allVisibleSelected ? 'Deselect All' : 'Select All'),
              ),
              TextButton(onPressed: onCancel, child: const Text('Cancel')),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: onAddToPlaylist,
                icon: const Icon(Icons.playlist_add, size: 18),
                label: const Text('Add to Playlist'),
              ),
            ],
          ),
          if (hasMore)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '"Select All" only covers the $visibleCount loaded so far — scroll down to load more first.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// =============================================================================
// Stats Row
// =============================================================================

class _LibraryStatsRow extends StatelessWidget {
  const _LibraryStatsRow({required this.stats});

  final LibraryScanStats stats;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 32,
      runSpacing: 12,
      children: [
        _StatChip(
          label: 'Total Videos',
          value: _formatCount(stats.totalVideos),
          icon: Icons.video_library_outlined,
        ),
        _StatChip(
          label: 'Last Scan',
          value: stats.lastScanTime != null
              ? formatScanTimestamp(stats.lastScanTime!)
              : 'Never',
          icon: Icons.schedule_outlined,
        ),
      ],
    );
  }

  String _formatCount(int count) {
    if (count >= 1000000) return '${(count / 1000000).toStringAsFixed(1)}M';
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}K';
    return '$count';
  }
}

class _StatChip extends StatelessWidget {
  const _StatChip({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: theme.dividerColor.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: kPrimaryColor),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// Video Card
// =============================================================================

class _VideoCard extends StatefulWidget {
  const _VideoCard({
    required this.video,
    required this.onTap,
    this.thumbnailService,
    this.selectionMode = false,
    this.selected = false,
  });

  final LocalVideoEntry video;
  final VoidCallback onTap;
  final ThumbnailService? thumbnailService;

  /// When true, tapping the card toggles [selected] instead of opening the
  /// video (see the multi-select "Add to Playlist" flow in the panel above).
  final bool selectionMode;
  final bool selected;

  @override
  State<_VideoCard> createState() => _VideoCardState();
}

class _VideoCardState extends State<_VideoCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final video = widget.video;
    final driveLetter = extractDriveLetter(video.filePath);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: kCardHoverDuration,
          curve: Curves.easeOutCubic,
          transform: Matrix4.diagonal3Values(_hovered ? kCardHoverScale : 1.0,
              _hovered ? kCardHoverScale : 1.0, 1.0),
          transformAlignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            // Light mode has no dark canvas to glow against, so its cards
            // need to earn depth from shadow work instead: a soft resting
            // shadow at rest, deepening (not just recoloring) on hover. Dark
            // mode keeps the original glow-only-on-hover treatment since the
            // near-black canvas already reads flat cards as "floating."
            boxShadow: theme.brightness == Brightness.dark
                ? (_hovered
                    ? [
                        BoxShadow(
                          color: kPrimaryColor.withValues(alpha: 0.22),
                          blurRadius: 24,
                          offset: const Offset(0, 8),
                        ),
                      ]
                    : const [])
                : [
                    BoxShadow(
                      color: _hovered
                          ? kPrimaryColor.withValues(alpha: 0.16)
                          : Colors.black.withValues(alpha: 0.06),
                      blurRadius: _hovered ? 24 : 12,
                      offset: Offset(0, _hovered ? 8 : 3),
                    ),
                  ],
          ),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: widget.selected
                  ? Border.all(color: kPrimaryColor, width: 2.5)
                  : null,
            ),
            child: Material(
              color: kCardFill(context),
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Thumbnail
                Expanded(
                  flex: 3,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      VideoFilePreview(
                        fileName: video.fileName,
                        thumbnailPath: video.thumbnailPath,
                        videoPath: video.filePath,
                        thumbnailService: widget.thumbnailService,
                      ),
                      if (widget.selectionMode)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: Icon(
                            widget.selected
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            color: widget.selected
                                ? kPrimaryColor
                                : Colors.white,
                            shadows: const [
                              Shadow(color: Colors.black54, blurRadius: 4),
                            ],
                            size: 22,
                          ),
                        ),
                      // Drive badge
                      if (driveLetter != null)
                        Positioned(
                          top: 8,
                          right: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: kPrimaryColor,
                              borderRadius: BorderRadius.circular(6),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 4,
                                  offset: Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Text(
                              driveLetter,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ),
                      // Play overlay on hover — fades in with the button
                      // springing up from 70% so the affordance feels alive
                      // instead of snapping into place.
                      IgnorePointer(
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOutCubic,
                          opacity: _hovered ? 1.0 : 0.0,
                          child: Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.black.withValues(alpha: 0.25),
                                  Colors.black.withValues(alpha: 0.55),
                                ],
                              ),
                            ),
                            child: Center(
                              child: AnimatedScale(
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutBack,
                                scale: _hovered ? 1.0 : 0.7,
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: kPrimaryColor,
                                    shape: BoxShape.circle,
                                    boxShadow: [
                                      BoxShadow(
                                        color: kPrimaryColor.withValues(
                                            alpha: 0.5),
                                        blurRadius: 20,
                                        spreadRadius: 2,
                                      ),
                                    ],
                                  ),
                                  child: const Icon(
                                    Icons.play_arrow,
                                    color: Colors.white,
                                    size: 28,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Format badge
                      if (video.format != null)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.7),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              video.format!.toUpperCase(),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ),
                      // Duration badge
                      if (video.duration != null)
                        Positioned(
                          right: 8,
                          bottom: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.75),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              video.duration!,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),

                // Info — enriched with metadata
                Expanded(
                  flex: 3,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Video name
                        Text(
                          video.displayName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                          ),
                        ),
                        const SizedBox(height: 8),
                        // Duration
                        if (video.duration != null)
                          _MetadataRow(
                            icon: Icons.schedule_outlined,
                            text: video.duration!,
                            theme: theme,
                          ),
                        // Resolution
                        if (video.resolution != null)
                          _MetadataRow(
                            icon: Icons.aspect_ratio_outlined,
                            text: video.resolution!,
                            theme: theme,
                          ),
                        // File size
                        if (video.fileSizeBytes != null)
                          _MetadataRow(
                            icon: Icons.sd_storage_outlined,
                            text: formatBytes(video.fileSizeBytes!),
                            theme: theme,
                          ),
                        // Last modified
                        if (video.lastModified != null)
                          _MetadataRow(
                            icon: Icons.calendar_today_outlined,
                            text: formatLastModified(video.lastModified!),
                            theme: theme,
                          ),
                      ],
                    ),
                  ),
                ),
              ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact icon + text row for video metadata display.
class _MetadataRow extends StatelessWidget {
  const _MetadataRow({
    required this.icon,
    required this.text,
    required this.theme,
  });

  final IconData icon;
  final String text;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Row(
        children: [
          Icon(
            icon,
            size: 12,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
          ),
          const SizedBox(width: 6),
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

// =============================================================================
// Empty & Loading States
// =============================================================================

class _ScanningState extends StatelessWidget {
  const _ScanningState({required this.stats});

  final LibraryScanStats stats;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 64,
            height: 64,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: kPrimaryColor,
            ),
          ),
          const SizedBox(height: 24),
          Text(
            'Scanning for videos...',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Searching all storage drives for video files',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (stats.totalVideos > 0) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: kPrimaryColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '${stats.totalVideos} videos found so far...',
                style: TextStyle(
                  color: kPrimaryColor,
                  fontWeight: FontWeight.w500,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _EmptyLibraryState extends StatelessWidget {
  const _EmptyLibraryState({required this.onScanVideos});

  final VoidCallback onScanVideos;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.5),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.video_library_outlined,
              size: 56,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'No videos found',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Scan your storage drives to discover video files',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: onScanVideos,
            icon: const Icon(Icons.radar),
            label: const Text('Scan Videos'),
          ),
        ],
      ),
    );
  }
}

class _EmptySearchState extends StatelessWidget {
  const _EmptySearchState({required this.query});

  final String query;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.search_off_outlined,
            size: 56,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
          ),
          const SizedBox(height: 16),
          Text(
            'No videos match "$query"',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Try a different search term',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
