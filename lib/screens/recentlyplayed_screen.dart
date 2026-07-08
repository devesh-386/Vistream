import 'package:flutter/material.dart';

import '../services/thumbnail_service.dart';
import 'screen_shared.dart';
import 'screen_widgets.dart';

/// Displays playback history in a desktop table and card hybrid layout.
class RecentlyPlayedScreen extends StatefulWidget {
  const RecentlyPlayedScreen({
    super.key,
    required this.onNavigate,
    this.thumbnailService,
    this.videos = const [],
    this.onVideoSelected,
    this.onPlayWithMode,
    this.onGetResumeSeconds,
    this.onClearProgress,
    this.onRefresh,
    this.activeVideoId,
    this.liveProgress = 0.0,
  });

  final ValueChanged<int> onNavigate;
  final VoidCallback? onRefresh;
  final ThumbnailService? thumbnailService;
  final List<VideoItem> videos;
  final String? activeVideoId;
  final double liveProgress;
  final ValueChanged<VideoItem>? onVideoSelected;

  /// Plays honoring the Resume vs Start Over choice (true = restart from 0).
  /// Preferred over [onClearProgress]; falls back to it when null.
  final void Function(VideoItem video, bool startOver)? onPlayWithMode;
  /// Returns the saved resume position in seconds for a video, or null if none.
  final Future<int?> Function(VideoItem)? onGetResumeSeconds;
  /// Clears the saved resume position for a video (called when user picks "Start Over").
  final Future<void> Function(VideoItem)? onClearProgress;

  @override
  State<RecentlyPlayedScreen> createState() => _RecentlyPlayedScreenState();
}

class _RecentlyPlayedScreenState extends State<RecentlyPlayedScreen> {
  TimeFilter _timeFilter = TimeFilter.allTime;
  String _searchQuery = '';

  List<VideoItem> get _filteredVideos {
    var videos = widget.videos;

    if (_searchQuery.isNotEmpty) {
      videos = videos
          .where((v) =>
              v.displayName.toLowerCase().contains(_searchQuery.toLowerCase()))
          .toList();
    }

    final now = DateTime.now();
    switch (_timeFilter) {
      case TimeFilter.today:
        videos = videos
            .where((v) =>
                v.lastPlayed != null &&
                now.difference(v.lastPlayed!).inHours < 24)
            .toList();
      case TimeFilter.thisWeek:
        videos = videos
            .where((v) =>
                v.lastPlayed != null &&
                now.difference(v.lastPlayed!).inDays < 7)
            .toList();
      case TimeFilter.thisMonth:
        videos = videos
            .where((v) =>
                v.lastPlayed != null &&
                now.difference(v.lastPlayed!).inDays < 30)
            .toList();
      case TimeFilter.allTime:
        break;
    }

    return videos;
  }

  Future<void> _onVideoTap(VideoItem video) async {
    final resumeSeconds = await widget.onGetResumeSeconds?.call(video);

    if (resumeSeconds != null && resumeSeconds > 0) {
      if (!mounted) return;
      final m = resumeSeconds ~/ 60;
      final s = resumeSeconds % 60;
      final timeLabel = '$m:${s.toString().padLeft(2, '0')}';

      final result = await showResumeDialog(
        context,
        message: 'Resume from $timeLabel?',
        showCancel: true,
      );

      if (!mounted) return;
      if (result == null) return; // dismissed
      final startOver = result == false;
      if (widget.onPlayWithMode != null) {
        // Preferred: explicitly tell the player where to start; no DB wipe.
        widget.onPlayWithMode!(video, startOver);
      } else {
        if (startOver) await widget.onClearProgress?.call(video);
        if (mounted) widget.onVideoSelected?.call(video);
      }
    } else {
      // No saved position — play directly without a dialog.
      widget.onVideoSelected?.call(video);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredVideos;
    final theme = Theme.of(context);
    final isWide = MediaQuery.sizeOf(context).width > 900;

    return DesktopShell(
      selectedIndex: 2,
      onNavigate: widget.onNavigate,
      onRefresh: widget.onRefresh,
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'History',
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Your playback history',
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    onChanged: (q) => setState(() => _searchQuery = q),
                    decoration: InputDecoration(
                      hintText: 'Search history...',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      filled: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                ...TimeFilter.values.map((filter) {
                  return Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: FilterChip(
                      label: Text(filter.label),
                      selected: _timeFilter == filter,
                      onSelected: (_) =>
                          setState(() => _timeFilter = filter),
                      selectedColor: kPrimaryColor.withValues(alpha: 0.15),
                      labelStyle: TextStyle(
                        color: _timeFilter == filter ? kPrimaryColor : null,
                        fontWeight: _timeFilter == filter
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  );
                }),
              ],
            ),
            const SizedBox(height: 28),
            Expanded(
              child: filtered.isEmpty
                  ? const EmptyStateView(
                      title: 'No Recent Videos',
                      subtitle: 'Videos you watch will appear here.',
                      icon: Icons.history,
                    )
                  : isWide
                      ? _HistoryTable(
                          videos: filtered,
                          thumbnailService: widget.thumbnailService,
                          activeVideoId: widget.activeVideoId,
                          liveProgress: widget.liveProgress,
                          onVideoTap: _onVideoTap,
                        )
                      : _HistoryCardList(
                          videos: filtered,
                          thumbnailService: widget.thumbnailService,
                          activeVideoId: widget.activeVideoId,
                          liveProgress: widget.liveProgress,
                          onVideoTap: _onVideoTap,
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryTable extends StatelessWidget {
  const _HistoryTable({
    required this.videos,
    this.thumbnailService,
    required this.activeVideoId,
    required this.liveProgress,
    required this.onVideoTap,
  });

  final List<VideoItem> videos;
  final ThumbnailService? thumbnailService;
  final String? activeVideoId;
  final double liveProgress;
  final ValueChanged<VideoItem> onVideoTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return DesktopCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.4),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(16),
              ),
            ),
            child: const Row(
              children: [
                _TableHeaderCell('Thumbnail', flex: 2),
                _TableHeaderCell('Title', flex: 4),
                _TableHeaderCell('Last Played', flex: 2),
                _TableHeaderCell('Progress', flex: 3),
                _TableHeaderCell('Duration', flex: 1),
              ],
            ),
          ),
          Expanded(
            child: ListView.separated(
              itemCount: videos.length,
              separatorBuilder: (_, __) => Divider(
                height: 1,
                color: theme.dividerColor.withValues(alpha: 0.3),
              ),
              itemBuilder: (context, index) {
                return _HistoryTableRow(
                  video: videos[index],
                  thumbnailService: thumbnailService,
                  isActive: activeVideoId == videos[index].id,
                  liveProgress: liveProgress,
                  onTap: () => onVideoTap(videos[index]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _TableHeaderCell extends StatelessWidget {
  const _TableHeaderCell(this.label, {required this.flex});

  final String label;
  final int flex;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      flex: flex,
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
      ),
    );
  }
}

class _HistoryTableRow extends StatefulWidget {
  const _HistoryTableRow({
    required this.video,
    this.thumbnailService,
    required this.isActive,
    required this.liveProgress,
    required this.onTap,
  });

  final VideoItem video;
  final ThumbnailService? thumbnailService;
  final bool isActive;
  final double liveProgress;
  final VoidCallback onTap;

  @override
  State<_HistoryTableRow> createState() => _HistoryTableRowState();
}

class _HistoryTableRowState extends State<_HistoryTableRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final video = widget.video;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered
            ? theme.colorScheme.onSurface.withValues(alpha: 0.04)
            : Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Row(
              children: [
                Expanded(
                  flex: 2,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 120,
                      child: VideoFilePreview(
                        fileName: video.fileName,
                        thumbnailPath: video.thumbnailPath,
                        videoPath: video.filePath,
                        thumbnailService: widget.thumbnailService,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  flex: 4,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          video.displayName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 4),
                        SourceBadge(sourceType: video.sourceType),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: video.lastPlayed != null
                      ? RelativeTimeWidget(
                          dateTime: video.lastPlayed!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      : Text(
                          '-',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                ),
                Expanded(
                  flex: 3,
                  child: video.completed && !widget.isActive
                      ? const _CompletedLabel()
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: widget.isActive
                                    ? widget.liveProgress
                                    : video.progress,
                                minHeight: 6,
                                backgroundColor:
                                    theme.colorScheme.surfaceContainerHighest,
                                color: kPrimaryColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              widget.isActive
                                  ? '${(widget.liveProgress * 100).round()}%'
                                  : '${(video.progress * 100).round()}%',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: widget.isActive
                                    ? kPrimaryColor
                                    : theme.colorScheme.onSurfaceVariant,
                                fontWeight:
                                    widget.isActive ? FontWeight.w600 : null,
                              ),
                            ),
                          ],
                        ),
                ),
                Expanded(
                  flex: 1,
                  child: Text(
                    video.duration ?? '-',
                    style: theme.textTheme.bodyMedium,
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

class _HistoryCardList extends StatelessWidget {
  const _HistoryCardList({
    required this.videos,
    this.thumbnailService,
    required this.activeVideoId,
    required this.liveProgress,
    required this.onVideoTap,
  });

  final List<VideoItem> videos;
  final ThumbnailService? thumbnailService;
  final String? activeVideoId;
  final double liveProgress;
  final ValueChanged<VideoItem> onVideoTap;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      itemCount: videos.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final video = videos[index];
        return _HistoryCompactCard(
          video: video,
          thumbnailService: thumbnailService,
          isActive: activeVideoId == video.id,
          liveProgress: liveProgress,
          onTap: () => onVideoTap(video),
        );
      },
    );
  }
}

/// Shown in History for a fully-watched video instead of a progress bar/percent.
class _CompletedLabel extends StatelessWidget {
  const _CompletedLabel();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const green = Color(0xFF2E7D32);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: 1.0,
            minHeight: 6,
            backgroundColor: theme.colorScheme.surfaceContainerHighest,
            color: green,
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.check_circle, size: 14, color: green),
            const SizedBox(width: 4),
            Text(
              'Completed',
              style: theme.textTheme.labelSmall?.copyWith(
                color: green,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _HistoryCompactCard extends StatefulWidget {
  const _HistoryCompactCard({
    required this.video,
    this.thumbnailService,
    required this.isActive,
    required this.liveProgress,
    required this.onTap,
  });

  final VideoItem video;
  final ThumbnailService? thumbnailService;
  final bool isActive;
  final double liveProgress;
  final VoidCallback onTap;

  @override
  State<_HistoryCompactCard> createState() => _HistoryCompactCardState();
}

class _HistoryCompactCardState extends State<_HistoryCompactCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final video = widget.video;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: kCardHoverDuration,
        transform: Matrix4.diagonal3Values(_hovered ? kCardHoverScale : 1.0,
            _hovered ? kCardHoverScale : 1.0, 1.0),
        transformAlignment: Alignment.center,
        child: DesktopCard(
          padding: const EdgeInsets.all(12),
          onTap: widget.onTap,
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 140,
                  child: VideoFilePreview(
                    fileName: video.fileName,
                    thumbnailPath: video.thumbnailPath,
                    videoPath: video.filePath,
                    thumbnailService: widget.thumbnailService,
                    progress: video.progress,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      video.displayName,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (video.sourceType == VideoSourceType.local) ...[
                      Row(
                        children: [
                          if (video.sourceDrive != null) ...[
                            Icon(Icons.storage_outlined, size: 12, color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6)),
                            const SizedBox(width: 4),
                            Text(
                              video.sourceDrive!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text('  •  ', style: TextStyle(color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4))),
                          ],
                          if (video.resolution != null) ...[
                            Text(
                              video.resolution!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text('  •  ', style: TextStyle(color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4))),
                          ],
                          if (video.fileSizeBytes != null)
                            Text(
                              formatBytes(video.fileSizeBytes!),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                    ],
                    video.lastPlayed != null
                        ? RelativeTimeWidget(
                            dateTime: video.lastPlayed!,
                            prefix: 'Played',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          )
                        : Text(
                            '-',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                    const SizedBox(height: 8),
                    if (video.completed && !widget.isActive)
                      const _CompletedLabel()
                    else
                      LinearProgressIndicator(
                        value: widget.isActive
                            ? widget.liveProgress
                            : video.progress,
                        backgroundColor:
                            theme.colorScheme.surfaceContainerHighest,
                        color: kPrimaryColor,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Text(video.duration ?? '-'),
            ],
          ),
        ),
      ),
    );
  }
}
