import 'package:flutter/material.dart';
import 'dart:async';

/// Primary brand color for the application — a vivid azure accent, inspired by
/// the elegant dark-navy reference design.
const Color kPrimaryColor = Color(0xFF1E9FE0);

/// Hover scale shared by every video card so the grow-on-hover effect feels
/// identical across Home, Favorites, Watch Later, Recently Played and the
/// local library (they had drifted between 1.02 and 1.03).
const double kCardHoverScale = 1.03;

/// Duration of the card hover grow animation.
const Duration kCardHoverDuration = Duration(milliseconds: 200);

/// Lighter azure used for brand gradients / highlights.
const Color kAccentLight = Color(0xFF5BC7F0);

/// Cinematic near-black canvas behind all pages (dark mode backdrop). A faint
/// blue undertone keeps it on-brand without the washed-out navy of the old
/// 0xFF0E3147 — content and thumbnails should glow against this, not compete.
const Color kBackgroundDark = Color(0xFF0A0D14);

/// Elevated charcoal with a faint blue tint, used for cards and panels.
const Color kSurfaceDark = Color(0xFF12161F);

/// Header bar — one step above the canvas so the glassy border reads.
const Color kHeaderDark = Color(0xFF0D1119);

/// Light-mode canvas — a cool, faintly blue-tinted off-white rather than
/// stark white, so it pairs with the same brand-glow treatment dark mode
/// gets instead of looking like a bare, untouched theme.
const Color kBackgroundLight = Color(0xFFF4F7FB);

/// Light-mode header bar — pure white lifts slightly above the tinted canvas.
const Color kHeaderLight = Color(0xFFFFFFFF);

/// Solid fill for card-style surfaces (video cards, panels), shared by every
/// screen. Dark mode uses [kSurfaceDark] with its natural contrast against
/// the near-black canvas. Light mode used to reuse a translucent
/// `surfaceContainerHighest.withValues(alpha: 0.3-0.6)` fill — that trick only
/// reads as "glassy" against a very dark backdrop; over the light tinted
/// canvas it just looked washed-out and muddy. Solid white lets these cards
/// pop with a crisp, defined edge instead, which is what light mode actually
/// needs to feel premium (elevation + clarity, not translucency).
Color kCardFill(BuildContext context) {
  final theme = Theme.of(context);
  return theme.brightness == Brightness.dark ? kSurfaceDark : Colors.white;
}

/// Sidebar width when expanded.
const double kSidebarWidth = 280;

/// Breakpoints for responsive desktop layout.
const double kBreakpointCompact = 800;
const double kBreakpointMedium = 1200;

/// Default page size for lazy-loaded folder and video lists.
const int kLibraryPageSize = 100;

/// Supported local video file extensions.
const List<String> kSupportedFormats = [
  'mp4',
  'mkv',
  'avi',
  'mov',
  'webm',
  'flv',
  'wmv',
];

enum VideoSourceType {
  local,
  network,
  youtube,
  instagram,
  facebook,
  vimeo,
  dailymotion,
  hls,
}

extension VideoSourceTypeLabel on VideoSourceType {
  String get label {
    switch (this) {
      case VideoSourceType.local:
        return 'Local';
      case VideoSourceType.network:
        return 'Network';
      case VideoSourceType.youtube:
        return 'YouTube';
      case VideoSourceType.instagram:
        return 'Instagram';
      case VideoSourceType.facebook:
        return 'Facebook';
      case VideoSourceType.vimeo:
        return 'Vimeo';
      case VideoSourceType.dailymotion:
        return 'Dailymotion';
      case VideoSourceType.hls:
        return 'HLS Stream';
    }
  }

  IconData get icon {
    switch (this) {
      case VideoSourceType.local:
        return Icons.folder_outlined;
      case VideoSourceType.network:
        return Icons.wifi_outlined;
      case VideoSourceType.youtube:
        return Icons.play_circle_outline;
      case VideoSourceType.instagram:
        return Icons.camera_alt_outlined;
      case VideoSourceType.facebook:
        return Icons.facebook_outlined;
      case VideoSourceType.vimeo:
        return Icons.video_library_outlined;
      case VideoSourceType.dailymotion:
        return Icons.movie_outlined;
      case VideoSourceType.hls:
        return Icons.stream_outlined;
    }
  }
}

enum UrlValidationState { empty, invalid, loading, ready }

enum HomeCategory {
  all,
  local,
  network,
  youtube,
  instagram,
  favorites,
  watchLater,
}

extension HomeCategoryLabel on HomeCategory {
  String get label {
    switch (this) {
      case HomeCategory.all:
        return 'All';
      case HomeCategory.local:
        return 'Local';
      case HomeCategory.network:
        return 'Network';
      case HomeCategory.youtube:
        return 'YouTube';
      case HomeCategory.instagram:
        return 'Instagram';
      case HomeCategory.favorites:
        return 'Favorites';
      case HomeCategory.watchLater:
        return 'Watch Later';
    }
  }
}

enum SortOption { recentlyAdded, name, duration, resolution }

extension SortOptionLabel on SortOption {
  String get label {
    switch (this) {
      case SortOption.recentlyAdded:
        return 'Recently Added';
      case SortOption.name:
        return 'Name';
      case SortOption.duration:
        return 'Duration';
      case SortOption.resolution:
        return 'Resolution';
    }
  }
}

enum TimeFilter { today, thisWeek, thisMonth, allTime }

extension TimeFilterLabel on TimeFilter {
  String get label {
    switch (this) {
      case TimeFilter.today:
        return 'Today';
      case TimeFilter.thisWeek:
        return 'This Week';
      case TimeFilter.thisMonth:
        return 'This Month';
      case TimeFilter.allTime:
        return 'All Time';
    }
  }
}

enum AppThemeMode { system, light, dark }

extension AppThemeModeLabel on AppThemeMode {
  String get label {
    switch (this) {
      case AppThemeMode.system:
        return 'System Theme';
      case AppThemeMode.light:
        return 'Light Theme';
      case AppThemeMode.dark:
        return 'Dark Theme';
    }
  }
}

enum StorageNodeKind { drive, folder, loadMore }

/// Aggregated statistics emitted by the local video scanning service.
class LibraryScanStats {
  const LibraryScanStats({
    required this.totalDrives,
    required this.totalFolders,
    required this.totalVideos,
    required this.storageUsedBytes,
    this.lastScanTime,
    this.isScanning = false,
  });

  const LibraryScanStats.empty()
      : totalDrives = 0,
        totalFolders = 0,
        totalVideos = 0,
        storageUsedBytes = 0,
        lastScanTime = null,
        isScanning = false;

  final int totalDrives;
  final int totalFolders;
  final int totalVideos;
  final int storageUsedBytes;
  final DateTime? lastScanTime;
  final bool isScanning;

  String get storageUsedFormatted => formatBytes(storageUsedBytes);

  String get lastScanTimeFormatted {
    if (lastScanTime == null) return 'Never';
    return formatRelativeDate(lastScanTime!);
  }
}

/// A storage drive discovered by the scanning service.
class StorageDrive {
  const StorageDrive({
    required this.id,
    required this.name,
    required this.rootPath,
    this.isExternal = false,
    this.hasChildren = true,
    this.totalBytes,
    this.usedBytes,
  });

  final String id;
  final String name;
  final String rootPath;
  final bool isExternal;
  final bool hasChildren;
  final int? totalBytes;
  final int? usedBytes;
}

/// A folder node in the storage tree. Children are loaded lazily.
class StorageFolderNode {
  const StorageFolderNode({
    required this.id,
    required this.name,
    required this.path,
    required this.driveId,
    this.parentId,
    this.hasChildren = true,
    this.childFolderCount,
    this.videoCount,
  });

  final String id;
  final String name;
  final String path;
  final String driveId;
  final String? parentId;
  final bool hasChildren;
  final int? childFolderCount;
  final int? videoCount;
}

/// A video file indexed by the scanning service.
class LocalVideoEntry {
  const LocalVideoEntry({
    required this.id,
    required this.fileName,
    required this.filePath,
    required this.folderId,
    this.fileSizeBytes,
    this.duration,
    this.durationSeconds,
    this.resolution,
    this.format,
    this.thumbnailPath,
    this.lastModified,
  });

  final String id;
  final String fileName;
  final String filePath;
  final String folderId;
  final int? fileSizeBytes;
  final String? duration;
  final int? durationSeconds;
  final String? resolution;
  final String? format;
  final String? thumbnailPath;
  final DateTime? lastModified;

  String get displayName {
    final dot = fileName.lastIndexOf('.');
    if (dot <= 0) return fileName;
    return fileName.substring(0, dot);
  }
}

/// Paginated result set for lazy loading large libraries.
class PagedResult<T> {
  const PagedResult({
    required this.items,
    required this.totalCount,
    required this.offset,
    required this.hasMore,
  });

  const PagedResult.empty()
      : items = const [],
        totalCount = 0,
        offset = 0,
        hasMore = false;

  final List<T> items;
  final int totalCount;
  final int offset;
  final bool hasMore;
}

/// Unified video item for playback and list screens (local or online sources).
class VideoItem {
  const VideoItem({
    required this.id,
    required this.displayName,
    required this.sourceType,
    this.filePath,
    this.fileName,
    this.duration,
    this.durationSeconds,
    this.resolution,
    this.fileSizeBytes,
    this.format,
    this.thumbnailPath,
    this.progress = 0.0,
    this.completed = false,
    this.lastWatched,
    this.lastPlayed,
    this.addedDate,
    this.lastModified,
    this.sourceDrive,
  });

  factory VideoItem.fromLocalEntry(LocalVideoEntry entry) {
    return VideoItem(
      id: entry.id,
      displayName: entry.displayName,
      sourceType: VideoSourceType.local,
      filePath: entry.filePath,
      fileName: entry.fileName,
      duration: entry.duration,
      durationSeconds: entry.durationSeconds,
      resolution: entry.resolution,
      fileSizeBytes: entry.fileSizeBytes,
      format: entry.format,
      thumbnailPath: entry.thumbnailPath,
      lastModified: entry.lastModified,
      sourceDrive: extractDriveLetter(entry.filePath),
    );
  }

  final String id;
  final String displayName;
  final VideoSourceType sourceType;
  final String? filePath;
  final String? fileName;
  final String? duration;
  final int? durationSeconds;
  final String? resolution;
  final int? fileSizeBytes;
  final String? format;
  final String? thumbnailPath;
  final double progress;

  /// True when the video has been watched to completion (>= 95%). Drives the
  /// History "Completed" state, distinct from a 0%/never-watched item.
  final bool completed;
  final DateTime? lastWatched;
  final DateTime? lastPlayed;
  final DateTime? addedDate;
  final DateTime? lastModified;
  final String? sourceDrive;

  String get title => displayName;

  String? get fileSize =>
      fileSizeBytes != null ? formatBytes(fileSizeBytes!) : null;
}

/// Contract consumed by the local library UI. Implemented by the scanning service.
abstract class LocalVideoScanService {
  Stream<LibraryScanStats> get statsStream;

  /// Fires when video metadata (duration/resolution) has been enriched after a
  /// scan, so the UI can reload to show the newly probed details.
  Stream<void> get videosUpdated;

  Future<List<StorageDrive>> getDrives();

  Future<PagedResult<StorageFolderNode>> getFolderChildren(
    String folderId, {
    int offset = 0,
    int limit = kLibraryPageSize,
  });

  Future<PagedResult<LocalVideoEntry>> getVideosInFolder(
    String folderId, {
    int offset = 0,
    int limit = kLibraryPageSize,
  });

  /// Return all indexed videos across all scanned folders, paginated.
  Future<PagedResult<LocalVideoEntry>> getAllVideos({
    int offset = 0,
    int limit = kLibraryPageSize,
    String? driveFilter,
  });

  Future<PagedResult<LocalVideoEntry>> searchVideos(
    String query, {
    int offset = 0,
    int limit = kLibraryPageSize,
    String? driveFilter,
  });

  Future<void> scanAllDrives();

  /// Scan only common user media folders (Videos, Downloads, etc.).
  Future<void> scanDefaultLocations();

  Future<void> scanFolder(String folderPath);

  Future<void> refreshScan();
}

/// Empty implementation for UI development until the scanning service is wired.
class UnconfiguredLocalVideoScanService implements LocalVideoScanService {
  const UnconfiguredLocalVideoScanService();

  @override
  Stream<LibraryScanStats> get statsStream =>
      Stream.value(const LibraryScanStats.empty());

  @override
  Stream<void> get videosUpdated => const Stream.empty();

  @override
  Future<List<StorageDrive>> getDrives() async => const [];

  @override
  Future<PagedResult<StorageFolderNode>> getFolderChildren(
    String folderId, {
    int offset = 0,
    int limit = kLibraryPageSize,
  }) async =>
      const PagedResult.empty();

  @override
  Future<PagedResult<LocalVideoEntry>> getVideosInFolder(
    String folderId, {
    int offset = 0,
    int limit = kLibraryPageSize,
  }) async =>
      const PagedResult.empty();

  @override
  Future<PagedResult<LocalVideoEntry>> getAllVideos({
    int offset = 0,
    int limit = kLibraryPageSize,
    String? driveFilter,
  }) async =>
      const PagedResult.empty();

  @override
  Future<PagedResult<LocalVideoEntry>> searchVideos(
    String query, {
    int offset = 0,
    int limit = kLibraryPageSize,
    String? driveFilter,
  }) async =>
      const PagedResult.empty();

  @override
  Future<void> scanAllDrives() async {}

  @override
  Future<void> scanDefaultLocations() async {}

  @override
  Future<void> scanFolder(String folderPath) async {}

  @override
  Future<void> refreshScan() async {}
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  return '${value.toStringAsFixed(unitIndex == 0 ? 0 : 1)} ${units[unitIndex]}';
}

/// Relative time based on elapsed duration (not calendar day):
///   < 1 min   → "just now"
///   < 1 hour  → "N min ago"
///   < 24 hrs  → "N hour(s) ago"
///   < 48 hrs  → "Yesterday"
///   otherwise → the date (M/D/YYYY)
/// Keying off the actual gap avoids the "0 days ago" glitch that happened when a
/// recent play crossed midnight (same <24h gap, different calendar day).
String formatRelativeDate(DateTime date) {
  final now = DateTime.now();
  final diff = now.difference(date);

  if (diff.inSeconds < 60) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  if (diff.inHours < 24) {
    return '${diff.inHours} ${diff.inHours == 1 ? 'hour' : 'hours'} ago';
  }
  if (diff.inHours < 48) return 'Yesterday';
  return '${date.month}/${date.day}/${date.year}';
}

String formatAddedDate(DateTime date) {
  return '${date.month}/${date.day}/${date.year}';
}

String formatScanTimestamp(DateTime date) {
  final now = DateTime.now();
  if (now.difference(date).inHours < 24 && now.day == date.day) {
    final hour = date.hour > 12 ? date.hour - 12 : (date.hour == 0 ? 12 : date.hour);
    final period = date.hour >= 12 ? 'PM' : 'AM';
    final minute = date.minute.toString().padLeft(2, '0');
    return 'Today at $hour:$minute $period';
  }
  return formatRelativeDate(date);
}

/// Widget that displays relative time and refreshes every 60 seconds to keep timestamps accurate.
/// Replaces frozen "5 min ago" displays with live-updating timestamps.
class RelativeTimeWidget extends StatefulWidget {
  final DateTime dateTime;
  final TextStyle? style;
  final String prefix;

  const RelativeTimeWidget({
    super.key,
    required this.dateTime,
    this.style,
    this.prefix = '',
  });

  @override
  State<RelativeTimeWidget> createState() => _RelativeTimeWidgetState();
}

class _RelativeTimeWidgetState extends State<RelativeTimeWidget> {
  late Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final time = formatRelativeDate(widget.dateTime);
    final text = widget.prefix.isNotEmpty ? '${widget.prefix} $time' : time;
    return Text(
      text,
      style: widget.style,
    );
  }
}

IconData iconForVideoExtension(String? fileName) {
  if (fileName == null) return Icons.video_file_outlined;
  final ext = fileName.contains('.') ? fileName.split('.').last.toLowerCase() : '';
  switch (ext) {
    case 'mp4':
    case 'm4v':
      return Icons.movie_outlined;
    case 'mkv':
    case 'avi':
    case 'wmv':
    case 'flv':
      return Icons.video_file_outlined;
    case 'webm':
      return Icons.stream_outlined;
    default:
      return Icons.video_file_outlined;
  }
}

/// Extracts the drive letter from a file path (e.g. "D:" from "D:\Videos\...").
String? extractDriveLetter(String path) {
  if (path.length >= 2 && path[1] == ':') {
    return '${path[0].toUpperCase()}:';
  }
  // Unix-style paths: return the root or mount point
  if (path.startsWith('/Volumes/')) {
    final parts = path.split('/');
    if (parts.length >= 3) return parts[2];
  }
  if (path.startsWith('/media/') || path.startsWith('/mnt/')) {
    final parts = path.split('/');
    if (parts.length >= 3) return parts[2];
  }
  return null;
}

/// Formats a [DateTime] as a short date/time string for card display.
String formatLastModified(DateTime date) {
  final now = DateTime.now();
  final diff = now.difference(date);
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24 && now.day == date.day) return '${diff.inHours}h ago';
  if (diff.inDays == 1) return 'Yesterday';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$month/$day/${date.year}';
}
