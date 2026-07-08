import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../services/thumbnail_service.dart';
import 'screen_shared.dart';

/// Desktop application shell with header bar and collapsible sidebar navigation.
class DesktopShell extends StatefulWidget {
  const DesktopShell({
    super.key,
    required this.selectedIndex,
    required this.onNavigate,
    required this.child,
    this.headerActions,
    this.onRefresh,
    this.showDefaultHeader = true,
  });

  final int selectedIndex;
  final ValueChanged<int> onNavigate;
  final Widget child;
  final List<Widget>? headerActions;

  /// When set, a refresh button is shown at the top-right of the header on this
  /// page. Reloads the page's data.
  final VoidCallback? onRefresh;
  final bool showDefaultHeader;

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  static const _navItems = [
    _NavItem(icon: Icons.home_outlined, activeIcon: Icons.home, label: 'Home'),
    _NavItem(
      icon: Icons.favorite_outline,
      activeIcon: Icons.favorite,
      label: 'Favorites',
    ),
    _NavItem(
      icon: Icons.history_outlined,
      activeIcon: Icons.history,
      label: 'History',
    ),
    _NavItem(
      icon: Icons.watch_later_outlined,
      activeIcon: Icons.watch_later,
      label: 'Watch Later',
    ),
    _NavItem(
      icon: Icons.playlist_play_outlined,
      activeIcon: Icons.playlist_play,
      label: 'Playlists',
    ),
    _NavItem(
      icon: Icons.settings_outlined,
      activeIcon: Icons.settings,
      label: 'Settings',
    ),
    _NavItem(
      icon: Icons.play_circle_outline,
      activeIcon: Icons.play_circle_filled,
      label: 'Player',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      body: Container(
        // Cinematic ambient backdrop: a faint brand glow bleeding down from
        // the header so pages read as lit space rather than a flat fill —
        // in both themes, tuned to each canvas color.
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -1.4),
            radius: 1.8,
            colors: [
              kPrimaryColor.withValues(alpha: isDark ? 0.10 : 0.06),
              isDark ? kBackgroundDark : kBackgroundLight,
            ],
            stops: const [0.0, 0.55],
          ),
        ),
        child: Column(
          children: [
            _HeaderBar(
              selectedIndex: widget.selectedIndex,
              onNavigate: widget.onNavigate,
              items: _navItems,
              actions: [
                if (widget.onRefresh != null)
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    tooltip: 'Refresh',
                    onPressed: widget.onRefresh,
                  ),
                ...?widget.headerActions,
              ],
              showDefault: widget.showDefaultHeader,
            ),
            Expanded(child: widget.child),
          ],
        ),
      ),
    );
  }
}

class _NavItem {
  const _NavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
}

class _HeaderBar extends StatelessWidget {
  const _HeaderBar({
    required this.selectedIndex,
    required this.onNavigate,
    required this.items,
    this.actions,
    required this.showDefault,
  });

  final int selectedIndex;
  final ValueChanged<int> onNavigate;
  final List<_NavItem> items;
  final List<Widget>? actions;
  final bool showDefault;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      height: 68,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: isDark ? kHeaderDark : kHeaderLight,
        border: Border(
          bottom: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : theme.dividerColor.withValues(alpha: 0.3),
          ),
        ),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: 0.35)
                : kPrimaryColor.withValues(alpha: 0.05),
            blurRadius: 12,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          // Brand logo button — navigate to Home
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => onNavigate(0),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      kPrimaryColor.withValues(alpha: 0.18),
                      kPrimaryColor.withValues(alpha: 0.06),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: kPrimaryColor.withValues(alpha: 0.25)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ShaderMask(
                      shaderCallback: (bounds) => const LinearGradient(
                        colors: [kPrimaryColor, kAccentLight],
                      ).createShader(bounds),
                      child: const Icon(
                        Icons.play_circle_filled,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 8),
                    ShaderMask(
                      shaderCallback: (bounds) => const LinearGradient(
                        colors: [kPrimaryColor, kAccentLight],
                      ).createShader(bounds),
                      child: Text(
                        'ViStream',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          fontSize: 17,
                          letterSpacing: -0.3,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 32),
          // Horizontal Navigation Tabs
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: List.generate(items.length, (index) {
                  final item = items[index];
                  final isSelected = selectedIndex == index;
                  return _HorizontalTabItem(
                    item: item,
                    selected: isSelected,
                    onTap: () => onNavigate(index),
                  );
                }),
              ),
            ),
          ),
          if (actions != null) ...actions!,
        ],
      ),
    );
  }
}

class _HorizontalTabItem extends StatefulWidget {
  const _HorizontalTabItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_HorizontalTabItem> createState() => _HorizontalTabItemState();
}

class _HorizontalTabItemState extends State<_HorizontalTabItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selected = widget.selected;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? kPrimaryColor.withValues(alpha: 0.13)
                : _hovered
                    ? theme.colorScheme.onSurface.withValues(alpha: 0.05)
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: Icon(
                  selected ? widget.item.activeIcon : widget.item.icon,
                  key: ValueKey(selected),
                  color: selected
                      ? kPrimaryColor
                      : theme.colorScheme.onSurfaceVariant,
                  size: 19,
                ),
              ),
              const SizedBox(width: 7),
              Text(
                widget.item.label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected
                      ? kPrimaryColor
                      : theme.colorScheme.onSurfaceVariant,
                  fontSize: 13.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Reusable desktop card container with soft shadow and rounded corners.
class DesktopCard extends StatefulWidget {
  const DesktopCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(24),
    this.onTap,
  });

  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;

  @override
  State<DesktopCard> createState() => _DesktopCardState();
}

class _DesktopCardState extends State<DesktopCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    // Interactive cards get a hover lift + brand-glow border; static cards
    // (no onTap) stay put so information panels don't dance under the cursor.
    final interactive = widget.onTap != null;
    final hovered = _hovered && interactive;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        transform: Matrix4.translationValues(0, hovered ? -2 : 0, 0),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: hovered
                  ? kPrimaryColor.withValues(alpha: isDark ? 0.18 : 0.12)
                  : Colors.black.withValues(alpha: isDark ? 0.25 : 0.04),
              blurRadius: hovered ? 24 : 20,
              offset: Offset(0, hovered ? 8 : 4),
            ),
          ],
        ),
        child: Material(
          color: kCardFill(context),
          elevation: 0,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(16),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              padding: widget.padding,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: hovered
                      ? kPrimaryColor.withValues(alpha: 0.45)
                      : isDark
                          ? Colors.white.withValues(alpha: 0.07)
                          : theme.dividerColor.withValues(alpha: 0.25),
                ),
              ),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Neutral file preview for local videos. Uses scanner-provided thumbnails when
/// available, and asynchronously generates thumbnails via [ThumbnailService]
/// when a [videoPath] is provided but no [thumbnailPath] is available.
class VideoFilePreview extends StatefulWidget {
  const VideoFilePreview({
    super.key,
    this.fileName,
    this.thumbnailPath,
    this.videoPath,
    this.thumbnailService,
    this.aspectRatio = 16 / 9,
    this.size,
    this.duration,
    this.showPlayOverlay = false,
    this.progress,
  });

  final String? fileName;
  final String? thumbnailPath;
  final String? videoPath;
  final ThumbnailService? thumbnailService;
  final double aspectRatio;
  final double? size;
  final String? duration;
  final bool showPlayOverlay;
  final double? progress;

  @override
  State<VideoFilePreview> createState() => _VideoFilePreviewState();
}

class _VideoFilePreviewState extends State<VideoFilePreview> {
  String? _resolvedThumbnail;
  bool _loading = false;
  StreamSubscription<ThumbnailUpdate>? _subscription;

  @override
  void initState() {
    super.initState();
    _resolvedThumbnail = widget.thumbnailPath;
    _tryLoadThumbnail();
  }

  @override
  void didUpdateWidget(covariant VideoFilePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.thumbnailPath != widget.thumbnailPath ||
        oldWidget.videoPath != widget.videoPath) {
      _resolvedThumbnail = widget.thumbnailPath;
      _tryLoadThumbnail();
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  void _tryLoadThumbnail() {
    // Already have a thumbnail path
    if (_resolvedThumbnail != null && _resolvedThumbnail!.isNotEmpty) {
      return;
    }

    // Need videoPath and thumbnailService to generate
    final service = widget.thumbnailService;
    final videoPath = widget.videoPath;
    if (service == null || videoPath == null || videoPath.isEmpty) return;

    setState(() => _loading = true);

    // Listen for updates from the service
    _subscription?.cancel();
    _subscription = service.updates.listen((update) {
      if (update.videoPath == videoPath && mounted) {
        setState(() {
          _resolvedThumbnail = update.thumbnailPath;
          _loading = false;
        });
        _subscription?.cancel();
      }
    });

    // Request the thumbnail
    service.getThumbnail(videoPath).then((path) {
      if (mounted && path != null) {
        setState(() {
          _resolvedThumbnail = path;
          _loading = false;
        });
        _subscription?.cancel();
      } else if (mounted) {
        setState(() => _loading = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = Stack(
      fit: StackFit.expand,
      children: [
        _PreviewBody(
          fileName: widget.fileName,
          thumbnailPath: _resolvedThumbnail,
          loading: _loading,
          theme: theme,
        ),
        if (widget.showPlayOverlay)
          Center(
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.5),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.play_arrow, color: Colors.white, size: 32),
            ),
          ),
        if (widget.progress != null && widget.progress! > 0) ...[
          // "X% watched" pill, bottom-left, sits just above the bar.
          Positioned(
            left: 8,
            bottom: 12,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.75),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.visibility_outlined,
                    size: 12,
                    color: kPrimaryColor,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${(widget.progress! * 100).round()}% watched',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Rounded, thicker progress bar pinned to the bottom edge.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              height: 6,
              color: Colors.black.withValues(alpha: 0.35),
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: widget.progress!.clamp(0.0, 1.0),
                child: Container(
                  decoration: BoxDecoration(
                    color: kPrimaryColor,
                    boxShadow: [
                      BoxShadow(
                        color: kPrimaryColor.withValues(alpha: 0.6),
                        blurRadius: 6,
                      ),
                    ],
                    borderRadius: const BorderRadius.only(
                      topRight: Radius.circular(3),
                      bottomRight: Radius.circular(3),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
        if (widget.duration != null)
          Positioned(
            right: 8,
            bottom: (widget.progress != null && widget.progress! > 0) ? 12 : 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.75),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                widget.duration!,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
      ],
    );

    if (widget.size != null) {
      return SizedBox(
        width: widget.size,
        height: widget.size! * (9 / 16),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: preview,
        ),
      );
    }

    return AspectRatio(aspectRatio: widget.aspectRatio, child: preview);
  }
}

class _PreviewBody extends StatelessWidget {
  const _PreviewBody({
    required this.fileName,
    required this.thumbnailPath,
    required this.loading,
    required this.theme,
  });

  final String? fileName;
  final String? thumbnailPath;
  final bool loading;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    // Show shimmer while loading
    if (loading) {
      return _ThumbnailShimmer(theme: theme);
    }

    if (thumbnailPath != null && thumbnailPath!.isNotEmpty) {
      if (thumbnailPath!.startsWith('http')) {
        return Image.network(
          thumbnailPath!,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) =>
              _FileIconFallback(fileName: fileName, theme: theme),
        );
      }

      final file = File(thumbnailPath!);
      if (file.existsSync()) {
        return Image.file(
          file,
          fit: BoxFit.cover,
          cacheWidth: 640,
          errorBuilder: (_, __, ___) =>
              _FileIconFallback(fileName: fileName, theme: theme),
        );
      }
    }

    return _FileIconFallback(fileName: fileName, theme: theme);
  }
}

/// Shimmer/pulse animation shown while a thumbnail is being generated.
class _ThumbnailShimmer extends StatefulWidget {
  const _ThumbnailShimmer({required this.theme});

  final ThemeData theme;

  @override
  State<_ThumbnailShimmer> createState() => _ThumbnailShimmerState();
}

class _ThumbnailShimmerState extends State<_ThumbnailShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);
    _animation = Tween<double>(begin: 0.3, end: 0.7).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Container(
          color: widget.theme.colorScheme.surfaceContainerHighest
              .withValues(alpha: _animation.value),
          child: Center(
            child: Icon(
              Icons.movie_creation_outlined,
              size: 32,
              color: widget.theme.colorScheme.onSurfaceVariant
                  .withValues(alpha: 0.3),
            ),
          ),
        );
      },
    );
  }
}

class _FileIconFallback extends StatelessWidget {
  const _FileIconFallback({
    required this.fileName,
    required this.theme,
  });

  final String? fileName;
  final ThemeData theme;

  String _extractExtension() {
    if (fileName == null) return '';
    final dot = fileName!.lastIndexOf('.');
    if (dot < 0 || dot == fileName!.length - 1) return '';
    return fileName!.substring(dot + 1).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final ext = _extractExtension();
    return Container(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              iconForVideoExtension(fileName),
              size: 36,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.45),
            ),
            if (ext.isNotEmpty) ...[
              const SizedBox(height: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurfaceVariant
                      .withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  ext,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.onSurfaceVariant
                        .withValues(alpha: 0.6),
                    letterSpacing: 0.8,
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

/// Hover-reveal action buttons for video cards.
class VideoCardActions extends StatelessWidget {
  const VideoCardActions({
    super.key,
    required this.actions,
  });

  final List<VideoAction> actions;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      alignment: WrapAlignment.center,
      children: actions.map((action) {
        return _ActionChip(
          icon: action.icon,
          label: action.label,
          onPressed: action.onPressed,
          isPrimary: action.isPrimary,
        );
      }).toList(),
    );
  }
}

class VideoAction {
  const VideoAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.isPrimary = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool isPrimary;
}

class _ActionChip extends StatefulWidget {
  const _ActionChip({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.isPrimary = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool isPrimary;

  @override
  State<_ActionChip> createState() => _ActionChipState();
}

class _ActionChipState extends State<_ActionChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered ? 1.05 : 1.0,
        duration: const Duration(milliseconds: 150),
        child: Material(
          color: widget.isPrimary
              ? kPrimaryColor
              : Colors.black.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: widget.onPressed,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(widget.icon, size: 16, color: Colors.white),
                  const SizedBox(width: 4),
                  Text(
                    widget.label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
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

/// Toolbar with search, sort, and filter for list screens.
class ScreenToolbar extends StatelessWidget {
  const ScreenToolbar({
    super.key,
    required this.searchHint,
    this.onSearchChanged,
    this.sortOptions,
    this.selectedSort,
    this.onSortChanged,
    this.filterChips,
    this.selectedFilter,
    this.onFilterChanged,
  });

  final String searchHint;
  final ValueChanged<String>? onSearchChanged;
  final List<String>? sortOptions;
  final String? selectedSort;
  final ValueChanged<String>? onSortChanged;
  final List<String>? filterChips;
  final String? selectedFilter;
  final ValueChanged<String>? onFilterChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Row(
      children: [
        Expanded(
          flex: 2,
          child: TextField(
            onChanged: onSearchChanged,
            decoration: InputDecoration(
              hintText: searchHint,
              prefixIcon: const Icon(Icons.search, size: 20),
              filled: true,
              fillColor: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.5),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            ),
          ),
        ),
        const SizedBox(width: 16),
        if (sortOptions != null && selectedSort != null)
          _ToolbarDropdown(
            label: 'Sort',
            icon: Icons.sort,
            value: selectedSort!,
            options: sortOptions!,
            onChanged: onSortChanged,
          ),
        if (filterChips != null) ...[
          const SizedBox(width: 12),
          _ToolbarDropdown(
            label: 'Filter',
            icon: Icons.filter_list,
            value: selectedFilter ?? filterChips!.first,
            options: filterChips!,
            onChanged: onFilterChanged,
          ),
        ],
      ],
    );
  }
}

class _ToolbarDropdown extends StatelessWidget {
  const _ToolbarDropdown({
    required this.label,
    required this.icon,
    required this.value,
    required this.options,
    this.onChanged,
  });

  final String label;
  final IconData icon;
  final String value;
  final List<String> options;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: label,
      onSelected: onChanged,
      itemBuilder: (context) => options
          .map(
            (option) => PopupMenuItem(
              value: option,
              child: Row(
                children: [
                  if (option == value)
                    Icon(Icons.check, size: 18, color: kPrimaryColor)
                  else
                    const SizedBox(width: 18),
                  const SizedBox(width: 8),
                  Text(option),
                ],
              ),
            ),
          )
          .toList(),
      child: OutlinedButton.icon(
        onPressed: null,
        icon: Icon(icon, size: 18),
        label: Text(value),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }
}

/// Empty state placeholder for list screens.
class EmptyStateView extends StatelessWidget {
  const EmptyStateView({
    super.key,
    required this.title,
    this.subtitle,
    this.icon = Icons.video_library_outlined,
  });

  final String title;
  final String? subtitle;
  final IconData icon;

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
              icon,
              size: 64,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            title,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 8),
            Text(
              subtitle!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Resume playback confirmation dialog.
Future<bool?> showResumeDialog(
  BuildContext context, {
  required String message,
  bool showCancel = false,
}) {
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Text('Resume Playback'),
      content: Text(message),
      actions: [
        if (showCancel)
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Start Over'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Resume'),
        ),
      ],
    ),
  );
}

/// Source type badge chip.
class SourceBadge extends StatelessWidget {
  const SourceBadge({super.key, required this.sourceType});

  final VideoSourceType sourceType;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: kPrimaryColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(sourceType.icon, size: 12, color: kPrimaryColor),
          const SizedBox(width: 4),
          Text(
            sourceType.label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: kPrimaryColor,
            ),
          ),
        ],
      ),
    );
  }
}

/// Section title with optional trailing action.
class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // Brand accent bar — anchors every section title with a shared visual
        // signature (gradient echoes the header logo treatment).
        Container(
          width: 4,
          height: subtitle != null ? 40 : 24,
          margin: const EdgeInsets.only(right: 12),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [kPrimaryColor, kAccentLight],
            ),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              if (subtitle != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    subtitle!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}

/// Snackbar helper for UI actions.
void showAppSnackBar(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      duration: const Duration(seconds: 2),
    ),
  );
}

/// Renders a thumbnail from a network URL (http) OR a local file path, falling
/// back to [fallbackIcon] when missing/unloadable. Shared by the playlist cards
/// and the player's playlist sidebar so local (file-path) thumbnails render too
/// — previously those surfaces only handled `http` URLs and dropped local ones.
class ThumbnailImage extends StatelessWidget {
  const ThumbnailImage({
    super.key,
    required this.thumbnailPath,
    this.fallbackIcon = Icons.movie_outlined,
    this.fit = BoxFit.cover,
    this.iconSize = 28,
  });

  final String? thumbnailPath;
  final IconData fallbackIcon;
  final BoxFit fit;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget fallback() => Container(
          color: theme.colorScheme.surfaceContainerHighest,
          child: Icon(
            fallbackIcon,
            size: iconSize,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        );

    final path = thumbnailPath;
    if (path == null || path.isEmpty) return fallback();
    if (path.startsWith('http')) {
      return Image.network(path, fit: fit, errorBuilder: (_, __, ___) => fallback());
    }
    final file = File(path);
    if (file.existsSync()) {
      return Image.file(
        file,
        fit: fit,
        cacheWidth: 640,
        errorBuilder: (_, __, ___) => fallback(),
      );
    }
    return fallback();
  }
}

/// Canonical list of player keyboard shortcuts (key label, action). Single
/// source of truth used by both the first-run overlay and the Settings guide.
const List<({String keys, String action})> kPlayerShortcuts = [
  (keys: 'Space', action: 'Play / Pause'),
  (keys: '← / →', action: 'Seek backward / forward 10s'),
  (keys: '↑ / ↓', action: 'Volume +5% / -5%'),
  (keys: 'Ctrl+← / →', action: 'Previous / Next video'),
  (keys: 'F', action: 'Fullscreen'),
  (keys: 'M', action: 'Mute / Unmute'),
  (keys: '< / >', action: 'Speed down / up'),
  (keys: 'Esc', action: 'Exit fullscreen'),
];

/// Shows the keyboard-shortcuts help dialog. Used for the first-run overlay and
/// the "View Keyboard Shortcuts" button in Settings.
Future<void> showKeyboardShortcutsDialog(BuildContext context) {
  final theme = Theme.of(context);
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Row(
        children: const [
          Icon(Icons.keyboard_outlined, color: kPrimaryColor),
          SizedBox(width: 10),
          Text('Keyboard Shortcuts'),
        ],
      ),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final s in kPlayerShortcuts)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        s.keys,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(s.action, style: theme.textTheme.bodyMedium),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            Text(
              'Tip: toggle "Show shortcut hints on hover" in Settings to see '
              'these keys on the player buttons.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Got it'),
        ),
      ],
    ),
  );
}

/// Context menu wrapper for desktop right-click interactions.
class DesktopContextMenu extends StatelessWidget {
  const DesktopContextMenu({
    super.key,
    required this.child,
    required this.menuItems,
  });

  final Widget child;
  final List<PopupMenuEntry<String>> menuItems;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onSecondaryTapDown: (details) async {
        final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
        final position = RelativeRect.fromRect(
          details.globalPosition & const Size(0, 0),
          Offset.zero & overlay.size,
        );
        await showMenu<String>(
          context: context,
          position: position,
          items: menuItems,
        );
      },
      child: child,
    );
  }
}

/// Keyboard shortcut display panel.
class KeyboardShortcutsPanel extends StatelessWidget {
  const KeyboardShortcutsPanel({super.key});

  static const _shortcuts = [
    ('Space', 'Play/Pause'),
    ('←', 'Backward'),
    ('→', 'Forward'),
    ('↑', 'Volume Up'),
    ('↓', 'Volume Down'),
    ('F', 'Fullscreen'),
    ('M', 'Mute'),
    ('Esc', 'Exit Fullscreen'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return DesktopCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.keyboard_outlined,
                  size: 20, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Text(
                'Keyboard Shortcuts',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: _shortcuts.map((shortcut) {
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: theme.dividerColor.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Text(
                      shortcut.$1,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    shortcut.$2,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}
