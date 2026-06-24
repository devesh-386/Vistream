import 'package:flutter/material.dart';

import '../services/thumbnail_service.dart';
import 'screen_shared.dart';
import 'screen_widgets.dart';

/// Displays saved videos for later viewing in a desktop grid layout.
class WatchLaterScreen extends StatefulWidget {
  const WatchLaterScreen({
    super.key,
    required this.onNavigate,
    this.thumbnailService,
    this.videos = const [],
    this.onVideoSelected,
    this.onRemoveVideo,
    this.onMoveToFavorites,
    this.onRefresh,
    this.activeVideoId,
    this.liveProgress = 0.0,
  });

  final ValueChanged<int> onNavigate;
  final ThumbnailService? thumbnailService;
  final List<VideoItem> videos;
  final String? activeVideoId;
  final double liveProgress;
  final ValueChanged<VideoItem>? onVideoSelected;
  final ValueChanged<VideoItem>? onRemoveVideo;
  final ValueChanged<VideoItem>? onMoveToFavorites;
  final VoidCallback? onRefresh;

  @override
  State<WatchLaterScreen> createState() => _WatchLaterScreenState();
}

class _WatchLaterScreenState extends State<WatchLaterScreen> {
  SortOption _sortOption = SortOption.recentlyAdded;
  String _searchQuery = '';
  String _filterSource = 'All Sources';
  late List<VideoItem> _videos;

  @override
  void initState() {
    super.initState();
    _videos = List.from(widget.videos);
  }

  @override
  void didUpdateWidget(covariant WatchLaterScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videos != widget.videos) {
      _videos = List.from(widget.videos);
    }
  }

  List<VideoItem> get _filteredVideos {
    var result = _videos;

    if (_searchQuery.isNotEmpty) {
      result = result
          .where((v) =>
              v.displayName.toLowerCase().contains(_searchQuery.toLowerCase()))
          .toList();
    }

    if (_filterSource != 'All Sources') {
      result = result
          .where((v) => v.sourceType.label == _filterSource)
          .toList();
    }

    switch (_sortOption) {
      case SortOption.recentlyAdded:
        result.sort((a, b) {
          if (a.addedDate == null && b.addedDate == null) return 0;
          if (a.addedDate == null) return 1;
          if (b.addedDate == null) return -1;
          return b.addedDate!.compareTo(a.addedDate!);
        });
      case SortOption.name:
        result.sort((a, b) => a.displayName.compareTo(b.displayName));
      case SortOption.duration:
        result.sort(
          (a, b) =>
              (b.durationSeconds ?? 0).compareTo(a.durationSeconds ?? 0),
        );
      case SortOption.resolution:
        result.sort(
          (a, b) => (b.resolution ?? '').compareTo(a.resolution ?? ''),
        );
    }

    return result;
  }

  void _removeVideo(VideoItem video) {
    // Optimistic update — remove from the visible list instantly, then sync.
    setState(() => _videos.removeWhere((v) => v.id == video.id));
    widget.onRemoveVideo?.call(video);
    showAppSnackBar(context, 'Removed from Watch Later');
  }

  void _moveToFavorites(VideoItem video) {
    // Leaves Watch Later immediately on move.
    setState(() => _videos.removeWhere((v) => v.id == video.id));
    widget.onMoveToFavorites?.call(video);
    showAppSnackBar(context, 'Moved to Favorites');
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredVideos;
    final theme = Theme.of(context);

    return DesktopShell(
      selectedIndex: 3,
      onNavigate: widget.onNavigate,
      onRefresh: widget.onRefresh,
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Watch Later',
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${_videos.length} videos saved for later',
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            ScreenToolbar(
              searchHint: 'Search watch later...',
              onSearchChanged: (q) => setState(() => _searchQuery = q),
              sortOptions: SortOption.values.map((s) => s.label).toList(),
              selectedSort: _sortOption.label,
              onSortChanged: (label) {
                setState(() {
                  _sortOption = SortOption.values.firstWhere(
                    (s) => s.label == label,
                  );
                });
              },
              filterChips: [
                'All Sources',
                ...VideoSourceType.values.map((s) => s.label),
              ],
              selectedFilter: _filterSource,
              onFilterChanged: (f) => setState(() => _filterSource = f),
            ),
            const SizedBox(height: 16),
            Expanded(
              child: filtered.isEmpty
                  ? const EmptyStateView(
                      title: 'Your Watch Later List Is Empty',
                      subtitle: 'Save videos to watch them later.',
                      icon: Icons.watch_later_outlined,
                    )
                  : _WatchLaterGrid(
                      videos: filtered,
                      thumbnailService: widget.thumbnailService,
                      activeVideoId: widget.activeVideoId,
                      liveProgress: widget.liveProgress,
                      onRemove: _removeVideo,
                      onMoveToFavorites: _moveToFavorites,
                      onPlay: widget.onVideoSelected,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WatchLaterGrid extends StatelessWidget {
  const _WatchLaterGrid({
    required this.videos,
    required this.onRemove,
    required this.onMoveToFavorites,
    this.thumbnailService,
    this.onPlay,
    this.activeVideoId,
    this.liveProgress = 0.0,
  });

  final List<VideoItem> videos;
  final ValueChanged<VideoItem> onRemove;
  final ValueChanged<VideoItem> onMoveToFavorites;
  final ThumbnailService? thumbnailService;
  final ValueChanged<VideoItem>? onPlay;
  final String? activeVideoId;
  final double liveProgress;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = constraints.maxWidth > 1200
            ? 4
            : constraints.maxWidth > 900
                ? 3
                : constraints.maxWidth > 600
                    ? 2
                    : 1;

        return GridView.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisSpacing: 14,
            crossAxisSpacing: 14,
            // Denser cards, less empty space below short metadata (Task 20).
            childAspectRatio: 0.78,
          ),
          itemCount: videos.length,
          itemBuilder: (context, index) {
            return _WatchLaterCard(
              video: videos[index],
              thumbnailService: thumbnailService,
              activeVideoId: activeVideoId,
              liveProgress: liveProgress,
              onRemove: () => onRemove(videos[index]),
              onMoveToFavorites: () => onMoveToFavorites(videos[index]),
              onPlay: () => onPlay?.call(videos[index]),
            );
          },
        );
      },
    );
  }
}

class _WatchLaterCard extends StatefulWidget {
  const _WatchLaterCard({
    required this.video,
    required this.onRemove,
    required this.onMoveToFavorites,
    this.thumbnailService,
    this.onPlay,
    this.activeVideoId,
    this.liveProgress = 0.0,
  });

  final VideoItem video;
  final VoidCallback onRemove;
  final VoidCallback onMoveToFavorites;
  final ThumbnailService? thumbnailService;
  final VoidCallback? onPlay;
  final String? activeVideoId;
  final double liveProgress;

  @override
  State<_WatchLaterCard> createState() => _WatchLaterCardState();
}

class _WatchLaterCardState extends State<_WatchLaterCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final video = widget.video;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        transform: Matrix4.diagonal3Values(_hovered ? 1.02 : 1.0, _hovered ? 1.02 : 1.0, 1.0),
        transformAlignment: Alignment.center,
        child: Material(
          color:
              theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  VideoFilePreview(
                    fileName: video.fileName,
                    thumbnailPath: video.thumbnailPath,
                    videoPath: video.filePath,
                    thumbnailService: widget.thumbnailService,
                    duration: video.duration,
                    showPlayOverlay: _hovered,
                    progress: widget.activeVideoId == video.id
                        ? widget.liveProgress
                        : video.progress,
                  ),
                  if (_hovered)
                    Positioned.fill(
                      child: Container(
                        color: Colors.black.withValues(alpha: 0.5),
                        child: Center(
                          child: VideoCardActions(
                            actions: [
                              VideoAction(
                                icon: Icons.play_arrow,
                                label: 'Play',
                                isPrimary: true,
                                onPressed: widget.onPlay ?? () {},
                              ),
                              VideoAction(
                                icon: Icons.remove_circle_outline,
                                label: 'Remove',
                                onPressed: widget.onRemove,
                              ),
                              VideoAction(
                                icon: Icons.favorite_outline,
                                label: 'Move To Favorites',
                                onPressed: widget.onMoveToFavorites,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(12),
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
                          _MetadataRow(
                            icon: Icons.schedule_outlined,
                            text: video.duration!,
                            theme: theme,
                          ),
                        if (video.resolution != null)
                          _MetadataRow(
                            icon: Icons.aspect_ratio_outlined,
                            text: video.resolution!,
                            theme: theme,
                          ),
                        if (video.fileSizeBytes != null)
                          _MetadataRow(
                            icon: Icons.sd_storage_outlined,
                            text: formatBytes(video.fileSizeBytes!),
                            theme: theme,
                          ),
                        if (video.lastModified != null)
                          _MetadataRow(
                            icon: Icons.calendar_today_outlined,
                            text: formatLastModified(video.lastModified!),
                            theme: theme,
                          ),
                        const Spacer(),
                        if (video.sourceDrive != null)
                          Row(
                            children: [
                              Icon(
                                Icons.storage_outlined,
                                size: 12,
                                color: kPrimaryColor.withValues(alpha: 0.7),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Drive ${video.sourceDrive}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: kPrimaryColor.withValues(alpha: 0.8),
                                  fontWeight: FontWeight.w600,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          )
                        else
                          SourceBadge(sourceType: video.sourceType),
                      ] else ...[
                        if (video.addedDate != null)
                          _MetadataRow(
                            icon: Icons.calendar_today_outlined,
                            text: 'Added ${formatAddedDate(video.addedDate!)}',
                            theme: theme,
                          ),
                        const Spacer(),
                        SourceBadge(sourceType: video.sourceType),
                      ],
                    ],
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
