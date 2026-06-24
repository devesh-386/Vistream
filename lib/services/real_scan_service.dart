import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import '../screens/screen_shared.dart';
import 'thumbnail_service.dart';

/// Real implementation of [LocalVideoScanService] that scans the local
/// filesystem for video files. Uses background [Isolate]s for heavy recursive
/// scanning to keep the UI responsive.
///
/// All data comes from actual disk — no mocks, no placeholders.
class RealLocalVideoScanService implements LocalVideoScanService {
  RealLocalVideoScanService();

  /// Thumbnail generation and caching service.
  final ThumbnailService thumbnailService = ThumbnailService();

  final StreamController<LibraryScanStats> _statsController =
      StreamController<LibraryScanStats>.broadcast();

  /// Fires after metadata enrichment updates the in-memory index, so the UI
  /// can reload and show newly probed duration/resolution.
  final StreamController<void> _videosUpdatedController =
      StreamController<void>.broadcast();

  /// In-memory index: folder path → list of video entries found there.
  final Map<String, List<LocalVideoEntry>> _videoIndex = {};

  /// In-memory folder tree: parent path → list of child folder paths.
  final Map<String, List<String>> _folderIndex = {};

  /// Cached drive list from the last detection.
  List<StorageDrive> _cachedDrives = [];

  /// Root paths covered by scans so far this session. A library refresh replays
  /// this set so it never narrows scope to a single drive (Task 15). Empty until
  /// the first scan runs.
  final Set<String> _scannedRoots = {};

  /// Current aggregate stats.
  LibraryScanStats _currentStats = const LibraryScanStats.empty();

  /// Whether a scan is currently in progress.
  bool _isScanning = false;

  /// Handle to the active scan isolate (if any).
  Isolate? _scanIsolate;
  ReceivePort? _scanReceivePort;

  /// System / hidden directories to skip during scanning.
  static const _skipDirNames = <String>{
    r'$Recycle.Bin',
    r'$RECYCLE.BIN',
    r'$WinREAgent',
    'System Volume Information',
    'Recovery',
    'PerfLogs',
    'Windows',
    'Windows.old',
    'ProgramData',
    'Program Files',
    'Program Files (x86)',
    'Config.Msi',
    'MSOCache',
    'pagefile.sys',
    'hiberfil.sys',
    'swapfile.sys',
    'DumpStack.log.tmp',
    // Developer / cache directories that produce false positives
    'node_modules',
    '.git',
    '.svn',
    '.hg',
    'AppData',
    'Application Data',
    'Local Settings',
    'Cache',
    'Caches',
    '.cache',
    '.npm',
    '.nuget',
    'npm-cache',
    'yarn-cache',
    'bower_components',
    'dist',
    'build',
    'out',
    'target',
    '.gradle',
    '.pub-cache',
    '__pycache__',
    'venv',
    '.venv',
    'site-packages',
    'Pods',
    'DerivedData',
    '.idea',
    '.vscode',
    'vendor',
    'Temp',
    'tmp',
    'Temporary Internet Files',
    'winsxs',
    'Package Cache',
    '.android',
    '.dartServer',
    // Common hidden / system dirs on Linux/macOS
    'proc',
    'sys',
    'dev',
    'run',
    'snap',
    'lost+found',
    '.Trash',
    '.Trashes',
    '.Spotlight-V100',
    '.fseventsd',
  };

  /// Minimum file size to count as a video (filters tiny/corrupt files).
  static const int _minVideoFileSizeBytes = 100 * 1024;

  /// Video file extensions we look for (lowercase, no dot).
  /// Note: 'ts' is intentionally excluded — it matches TypeScript source files.
  static const _videoExtensions = <String>{
    'mp4', 'mkv', 'avi', 'mov', 'webm', 'flv', 'wmv',
    'm4v', 'mpg', 'mpeg', '3gp', 'ogv', 'vob',
    'mts', 'm2ts', 'divx', 'asf', 'rm', 'rmvb',
  };

  @override
  Stream<LibraryScanStats> get statsStream => _statsController.stream;

  @override
  Stream<void> get videosUpdated => _videosUpdatedController.stream;

  // ---------------------------------------------------------------------------
  // Drive Detection
  // ---------------------------------------------------------------------------

  @override
  Future<List<StorageDrive>> getDrives() async {
    final drives = <StorageDrive>[];

    if (Platform.isWindows) {
      // Check drive letters A–Z
      for (var code = 65; code <= 90; code++) {
        final letter = String.fromCharCode(code);
        final root = '$letter:\\';
        try {
          final dir = Directory(root);
          if (dir.existsSync()) {
            final isExternal = letter != 'C';
            drives.add(StorageDrive(
              id: root,
              name: '$letter:',
              rootPath: root,
              isExternal: isExternal,
              hasChildren: true,
            ));
          }
        } catch (_) {
          // Drive letter not available — skip
        }
      }
    } else if (Platform.isMacOS) {
      // Root volume
      drives.add(const StorageDrive(
        id: '/',
        name: 'Macintosh HD',
        rootPath: '/',
        hasChildren: true,
      ));
      // External volumes
      try {
        final volumes = Directory('/Volumes');
        if (volumes.existsSync()) {
          for (final entity in volumes.listSync()) {
            if (entity is Directory) {
              final name = entity.path.split('/').last;
              if (name != 'Macintosh HD') {
                drives.add(StorageDrive(
                  id: entity.path,
                  name: name,
                  rootPath: entity.path,
                  isExternal: true,
                  hasChildren: true,
                ));
              }
            }
          }
        }
      } catch (_) {}
    } else {
      // Linux
      drives.add(const StorageDrive(
        id: '/',
        name: '/',
        rootPath: '/',
        hasChildren: true,
      ));

      // /mnt and /media mount points
      for (final mountBase in ['/mnt', '/media']) {
        try {
          final dir = Directory(mountBase);
          if (dir.existsSync()) {
            for (final entity in dir.listSync()) {
              if (entity is Directory) {
                final name = entity.path.split('/').last;
                drives.add(StorageDrive(
                  id: entity.path,
                  name: name,
                  rootPath: entity.path,
                  isExternal: true,
                  hasChildren: true,
                ));
              }
            }
          }
        } catch (_) {}
      }
    }

    _cachedDrives = drives;
    _emitStats();
    return drives;
  }

  // ---------------------------------------------------------------------------
  // Folder Children (lazy, paginated)
  // ---------------------------------------------------------------------------

  @override
  Future<PagedResult<StorageFolderNode>> getFolderChildren(
    String folderId, {
    int offset = 0,
    int limit = kLibraryPageSize,
  }) async {
    try {
      final dir = Directory(folderId);
      if (!dir.existsSync()) {
        return const PagedResult.empty();
      }

      final allSubDirs = <Directory>[];

      await for (final entity in dir.list(followLinks: false)) {
        if (entity is Directory) {
          final name = _baseName(entity.path);
          // Skip hidden and system directories
          if (name.startsWith('.') || _skipDirNames.contains(name)) {
            continue;
          }
          allSubDirs.add(entity);
        }
      }

      // Sort alphabetically
      allSubDirs.sort(
        (a, b) => _baseName(a.path)
            .toLowerCase()
            .compareTo(_baseName(b.path).toLowerCase()),
      );

      // Cache in folder index
      _folderIndex[folderId] = allSubDirs.map((d) => d.path).toList();

      final totalCount = allSubDirs.length;
      final pageEnd = (offset + limit).clamp(0, totalCount);
      final page = allSubDirs.sublist(offset, pageEnd);

      final items = <StorageFolderNode>[];
      for (final subDir in page) {
        final hasChildren = await _hasSubDirectories(subDir);
        items.add(StorageFolderNode(
          id: subDir.path,
          name: _baseName(subDir.path),
          path: subDir.path,
          driveId: _driveIdForPath(subDir.path),
          parentId: folderId,
          hasChildren: hasChildren,
        ));
      }

      return PagedResult(
        items: items,
        totalCount: totalCount,
        offset: offset,
        hasMore: pageEnd < totalCount,
      );
    } catch (_) {
      // Permission denied or other IO error
      return const PagedResult.empty();
    }
  }

  // ---------------------------------------------------------------------------
  // Videos in Folder (paginated)
  // ---------------------------------------------------------------------------

  @override
  Future<PagedResult<LocalVideoEntry>> getVideosInFolder(
    String folderId, {
    int offset = 0,
    int limit = kLibraryPageSize,
  }) async {
    // Try cached index first
    if (_videoIndex.containsKey(folderId)) {
      return _paginateVideos(_videoIndex[folderId]!, offset, limit);
    }

    // Otherwise scan the folder on-demand
    try {
      final dir = Directory(folderId);
      if (!dir.existsSync()) {
        return const PagedResult.empty();
      }

      final videos = <LocalVideoEntry>[];

      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          final ext = _fileExtension(entity.path);
          if (_videoExtensions.contains(ext)) {
            final stat = await entity.stat();
            if (stat.size < _minVideoFileSizeBytes) continue;
            videos.add(LocalVideoEntry(
              id: entity.path,
              fileName: _baseName(entity.path),
              filePath: entity.path,
              folderId: folderId,
              fileSizeBytes: stat.size,
              format: ext,
              lastModified: stat.modified,
            ));
          }
        }
      }

      // Sort by name
      videos.sort((a, b) =>
          a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase()));

      // Cache for future access
      _videoIndex[folderId] = videos;

      return _paginateVideos(videos, offset, limit);
    } catch (_) {
      return const PagedResult.empty();
    }
  }

  // ---------------------------------------------------------------------------
  // Search
  // ---------------------------------------------------------------------------

  @override
  Future<PagedResult<LocalVideoEntry>> searchVideos(
    String query, {
    int offset = 0,
    int limit = kLibraryPageSize,
    String? driveFilter,
  }) async {
    if (query.trim().isEmpty) {
      return const PagedResult.empty();
    }

    final lowerQuery = query.toLowerCase();
    final matches = <LocalVideoEntry>[];

    for (final videos in _videoIndex.values) {
      for (final video in videos) {
        if (video.fileName.toLowerCase().contains(lowerQuery)) {
          if (driveFilter == null || extractDriveLetter(video.filePath) == driveFilter) {
            matches.add(video);
          }
        }
      }
    }

    // Sort matches by name
    matches.sort((a, b) =>
        a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase()));

    return _paginateVideos(matches, offset, limit);
  }

  // ---------------------------------------------------------------------------
  // Get All Videos (flat list across all folders)
  // ---------------------------------------------------------------------------

  @override
  Future<PagedResult<LocalVideoEntry>> getAllVideos({
    int offset = 0,
    int limit = kLibraryPageSize,
    String? driveFilter,
  }) async {
    final allVideos = <LocalVideoEntry>[];

    for (final videos in _videoIndex.values) {
      for (final video in videos) {
        if (driveFilter == null || extractDriveLetter(video.filePath) == driveFilter) {
          allVideos.add(video);
        }
      }
    }

    // Sort by filename
    allVideos.sort((a, b) =>
        a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase()));

    return _paginateVideos(allVideos, offset, limit);
  }

  // ---------------------------------------------------------------------------
  // Scanning
  // ---------------------------------------------------------------------------

  @override
  Future<void> scanAllDrives() async {
    if (_isScanning) return;

    // Ensure drives are loaded
    if (_cachedDrives.isEmpty) {
      await getDrives();
    }

    final drivePaths = _cachedDrives.map((d) => d.rootPath).toList();
    await _runBackgroundScan(drivePaths);
  }

  /// Scans only common user media folders (Videos, Downloads, etc.).
  /// This is the recommended default — avoids scanning the entire filesystem.
  @override
  Future<void> scanDefaultLocations() async {
    if (_isScanning) return;

    final paths = _defaultUserVideoPaths();
    if (paths.isEmpty) {
      await getDrives();
      return;
    }

    await _runBackgroundScan(paths);
  }

  /// Returns standard user folders that typically contain videos.
  static List<String> _defaultUserVideoPaths() {
    final paths = <String>[];

    if (Platform.isWindows) {
      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile != null) {
        for (final folder in [
          'Videos',
          'Downloads',
          'Desktop',
          'Documents',
        ]) {
          final path = '$userProfile${Platform.pathSeparator}$folder';
          if (Directory(path).existsSync()) {
            paths.add(path);
          }
        }
      }
    } else if (Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home != null) {
        for (final folder in ['Movies', 'Downloads', 'Desktop', 'Documents']) {
          final path = '$home/$folder';
          if (Directory(path).existsSync()) {
            paths.add(path);
          }
        }
      }
    } else {
      final home = Platform.environment['HOME'];
      if (home != null) {
        for (final folder in ['Videos', 'Downloads', 'Desktop', 'Documents']) {
          final path = '$home/$folder';
          if (Directory(path).existsSync()) {
            paths.add(path);
          }
        }
      }
    }

    return paths;
  }

  @override
  Future<void> scanFolder(String folderPath) async {
    if (_isScanning) return;
    await _runBackgroundScan([folderPath]);
  }

  @override
  Future<void> refreshScan() async {
    if (_isScanning) {
      _finishScan();
    }
    _videoIndex.clear();
    _folderIndex.clear();
    _currentStats = const LibraryScanStats.empty();
    _emitStats();

    // Re-detect drives (a drive may have been added/removed since last scan).
    await getDrives();

    // Replay every root that was scanned this session so the refresh covers the
    // same scope as before — C:, D:, external drives, and any folders the user
    // browsed into. Without this, refresh would silently drop everything except
    // the default user folders and the visible count would shrink (Task 15).
    final roots = _scannedRoots
        .where((path) => Directory(path).existsSync())
        .toList();

    if (roots.isNotEmpty) {
      await _runBackgroundScan(roots);
    } else {
      // First-run / nothing scanned yet — fall back to the default locations.
      await scanDefaultLocations();
    }
  }

  // ---------------------------------------------------------------------------
  // Background Isolate Scan
  // ---------------------------------------------------------------------------

  Future<void> _runBackgroundScan(List<String> rootPaths) async {
    _isScanning = true;
    // Remember every root we scan so refreshScan() can replay the full set
    // (Task 15 — refresh must never reduce the visible video count).
    _scannedRoots.addAll(rootPaths);
    _emitStats();

    _scanReceivePort = ReceivePort();
    final errorPort = ReceivePort();

    try {
      _scanIsolate = await Isolate.spawn(
        _scanIsolateEntry,
        _ScanRequest(
          rootPaths: rootPaths,
          sendPort: _scanReceivePort!.sendPort,
          videoExtensions: _videoExtensions.toList(),
          skipDirNames: _skipDirNames.toList(),
        ),
        onError: errorPort.sendPort,
      );

      // Listen for errors
      errorPort.listen((error) {
        // Isolate error — stop scanning
        _finishScan();
      });

      await for (final message in _scanReceivePort!) {
        if (message is _ScanProgress) {
          // Merge progress into our index
          for (final entry in message.videos.entries) {
            _videoIndex[entry.key] = entry.value;
          }

          _currentStats = LibraryScanStats(
            totalDrives: _cachedDrives.length,
            totalFolders: message.totalFolders,
            totalVideos: message.totalVideos,
            storageUsedBytes: message.storageUsedBytes,
            lastScanTime: DateTime.now(),
            isScanning: true,
          );
          _statsController.add(_currentStats);
        } else if (message is _ScanComplete) {
          // Final merge
          for (final entry in message.videos.entries) {
            _videoIndex[entry.key] = entry.value;
          }

          _currentStats = LibraryScanStats(
            totalDrives: _cachedDrives.length,
            totalFolders: message.totalFolders,
            totalVideos: message.totalVideos,
            storageUsedBytes: message.storageUsedBytes,
            lastScanTime: DateTime.now(),
            isScanning: false,
          );
          _statsController.add(_currentStats);
          _finishScan();

          // Preload thumbnails for discovered videos
          final allPaths = <String>[];
          for (final videos in _videoIndex.values) {
            for (final v in videos) {
              allPaths.add(v.filePath);
            }
          }
          thumbnailService.preloadThumbnails(allPaths);

          // Enrich videos with metadata from ffprobe (async, non-blocking)
          _enrichVideoMetadata();

          break;
        }
      }
    } catch (_) {
      _finishScan();
    } finally {
      errorPort.close();
    }
  }

  void _finishScan() {
    _isScanning = false;
    _scanIsolate?.kill(priority: Isolate.immediate);
    _scanIsolate = null;
    _scanReceivePort?.close();
    _scanReceivePort = null;
    _emitStats();
  }

  /// Top-level function that runs inside the scan isolate.
  static void _scanIsolateEntry(_ScanRequest request) {
    final videoExtensions = request.videoExtensions.toSet();
    final skipDirNames = request.skipDirNames.toSet();

    final allVideos = <String, List<LocalVideoEntry>>{};
    var totalFolders = 0;
    var totalVideos = 0;
    var storageUsedBytes = 0;
    var foldersScanned = 0;

    void scanDirectory(Directory dir) {
      try {
        final entities = dir.listSync(followLinks: false);
        final folderVideos = <LocalVideoEntry>[];

        for (final entity in entities) {
          if (entity is File) {
            final ext = _fileExtensionStatic(entity.path);
            if (videoExtensions.contains(ext)) {
              try {
                final stat = entity.statSync();
                if (stat.size < _minVideoFileSizeBytes) continue;
                folderVideos.add(LocalVideoEntry(
                  id: entity.path,
                  fileName: _baseNameStatic(entity.path),
                  filePath: entity.path,
                  folderId: dir.path,
                  fileSizeBytes: stat.size,
                  format: ext,
                  lastModified: stat.modified,
                ));
                totalVideos++;
                storageUsedBytes += stat.size;
              } catch (_) {
                // Cannot stat file — skip
              }
            }
          } else if (entity is Directory) {
            final name = _baseNameStatic(entity.path);
            if (!name.startsWith('.') && !skipDirNames.contains(name)) {
              totalFolders++;
              scanDirectory(entity);
            }
          }
        }

        if (folderVideos.isNotEmpty) {
          folderVideos.sort((a, b) =>
              a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase()));
          allVideos[dir.path] = folderVideos;
        }

        foldersScanned++;

        // Send progress every 500 folders
        if (foldersScanned % 500 == 0) {
          request.sendPort.send(_ScanProgress(
            videos: Map<String, List<LocalVideoEntry>>.from(allVideos),
            totalFolders: totalFolders,
            totalVideos: totalVideos,
            storageUsedBytes: storageUsedBytes,
          ));
        }
      } catch (_) {
        // Permission denied or other error — skip this directory
      }
    }

    for (final rootPath in request.rootPaths) {
      final rootDir = Directory(rootPath);
      if (rootDir.existsSync()) {
        totalFolders++;
        scanDirectory(rootDir);
      }
    }

    // Send final complete message
    request.sendPort.send(_ScanComplete(
      videos: allVideos,
      totalFolders: totalFolders,
      totalVideos: totalVideos,
      storageUsedBytes: storageUsedBytes,
    ));
  }

  // ---------------------------------------------------------------------------
  // Dispose
  // ---------------------------------------------------------------------------

  void dispose() {
    _finishScan();
    _statsController.close();
    _videosUpdatedController.close();
    thumbnailService.dispose();
  }

  /// True when [path] lives on an external/removable drive (not the system C:
  /// drive on Windows, or a /Volumes//mnt//media mount elsewhere). Used to throttle
  /// I/O on slow drives (Task 13).
  static bool _isExternalPath(String path) {
    if (Platform.isWindows) {
      if (path.length < 2 || path[1] != ':') return false;
      return path[0].toUpperCase() != 'C';
    }
    return path.startsWith('/Volumes/') ||
        path.startsWith('/mnt/') ||
        path.startsWith('/media/');
  }

  /// Enriches video entries with duration and resolution metadata from ffprobe.
  /// Runs asynchronously and emits stats updates as metadata arrives.
  Future<void> _enrichVideoMetadata() async {
    final folderPaths = List<String>.from(_videoIndex.keys);
    // Enrich internal-drive folders first so the user's main library fills in
    // quickly, leaving slow external drives for last (Task 13).
    folderPaths.sort((a, b) {
      final ea = _isExternalPath(a) ? 1 : 0;
      final eb = _isExternalPath(b) ? 1 : 0;
      return ea.compareTo(eb);
    });
    for (final folderPath in folderPaths) {
      final videos = _videoIndex[folderPath];
      if (videos == null) continue;

      final updatedVideos = List<LocalVideoEntry>.from(videos);

      // Collect only the entries that still need metadata.
      final pending = <int>[];
      for (var i = 0; i < updatedVideos.length; i++) {
        final v = updatedVideos[i];
        if (v.duration == null || v.resolution == null) pending.add(i);
      }

      // Probe in bounded-concurrency batches so many files resolve quickly
      // instead of one slow ffprobe at a time. Emit an update after each batch
      // so duration/resolution fill in progressively rather than all at once.
      //
      // External/removable drives are far slower than the system disk, so a high
      // concurrency there saturates the bus and makes browsing lag. Probe those
      // more gently (Task 13).
      final concurrency = _isExternalPath(folderPath) ? 2 : 6;
      for (var start = 0; start < pending.length; start += concurrency) {
        final batch = pending.skip(start).take(concurrency).toList();
        final metas = await Future.wait(
          batch.map((i) =>
              thumbnailService.probeVideoMetadata(updatedVideos[i].filePath)),
        );

        var changed = false;
        for (var j = 0; j < batch.length; j++) {
          final meta = metas[j];
          if (meta == null) continue;
          final i = batch[j];
          final video = updatedVideos[i];
          updatedVideos[i] = LocalVideoEntry(
            id: video.id,
            fileName: video.fileName,
            filePath: video.filePath,
            folderId: video.folderId,
            fileSizeBytes: video.fileSizeBytes,
            duration: meta['duration'] as String? ?? video.duration,
            durationSeconds:
                meta['durationSeconds'] as int? ?? video.durationSeconds,
            resolution: meta['resolution'] as String? ?? video.resolution,
            format: video.format,
            thumbnailPath: video.thumbnailPath,
            lastModified: video.lastModified,
          );
          changed = true;
        }

        if (changed && _videoIndex.containsKey(folderPath)) {
          _videoIndex[folderPath] = List<LocalVideoEntry>.from(updatedVideos);
          // Notify the UI so freshly probed metadata appears as it arrives.
          if (!_videosUpdatedController.isClosed) {
            _videosUpdatedController.add(null);
          }
        }
      }
    }

    // Emit updated stats + a final refresh so the UI shows all metadata.
    _emitStats();
    if (!_videosUpdatedController.isClosed) {
      _videosUpdatedController.add(null);
    }
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  void _emitStats() {
    _currentStats = LibraryScanStats(
      totalDrives: _cachedDrives.length,
      totalFolders: _folderIndex.values.fold(0, (sum, l) => sum + l.length),
      totalVideos: _videoIndex.values.fold(0, (sum, l) => sum + l.length),
      storageUsedBytes: _videoIndex.values.fold(
        0,
        (sum, list) =>
            sum + list.fold(0, (s, v) => s + (v.fileSizeBytes ?? 0)),
      ),
      lastScanTime: _currentStats.lastScanTime,
      isScanning: _isScanning,
    );
    if (!_statsController.isClosed) {
      _statsController.add(_currentStats);
    }
  }

  PagedResult<LocalVideoEntry> _paginateVideos(
    List<LocalVideoEntry> all,
    int offset,
    int limit,
  ) {
    final totalCount = all.length;
    final pageEnd = (offset + limit).clamp(0, totalCount);
    final page = all.sublist(offset.clamp(0, totalCount), pageEnd);

    return PagedResult(
      items: page,
      totalCount: totalCount,
      offset: offset,
      hasMore: pageEnd < totalCount,
    );
  }

  Future<bool> _hasSubDirectories(Directory dir) async {
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is Directory) {
          final name = _baseName(entity.path);
          if (!name.startsWith('.') && !_skipDirNames.contains(name)) {
            return true;
          }
        }
      }
    } catch (_) {
      // Permission denied — treat as no children
    }
    return false;
  }

  String _baseName(String path) {
    // Handle both / and \ separators
    final sep = path.contains('\\') ? '\\' : '/';
    var cleaned = path;
    // Remove trailing separator if present (except for root like C:\)
    while (cleaned.length > 3 && cleaned.endsWith(sep)) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    final lastSep = cleaned.lastIndexOf(sep);
    if (lastSep == -1) return cleaned;
    return cleaned.substring(lastSep + 1);
  }

  String _fileExtension(String path) {
    final dot = path.lastIndexOf('.');
    if (dot == -1 || dot == path.length - 1) return '';
    return path.substring(dot + 1).toLowerCase();
  }

  String _driveIdForPath(String path) {
    for (final drive in _cachedDrives) {
      if (path.startsWith(drive.rootPath)) {
        return drive.id;
      }
    }
    return path;
  }

  // Static versions for use inside isolate (no access to instance)
  static String _baseNameStatic(String path) {
    final sep = path.contains('\\') ? '\\' : '/';
    var cleaned = path;
    while (cleaned.length > 3 && cleaned.endsWith(sep)) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    final lastSep = cleaned.lastIndexOf(sep);
    if (lastSep == -1) return cleaned;
    return cleaned.substring(lastSep + 1);
  }

  static String _fileExtensionStatic(String path) {
    final dot = path.lastIndexOf('.');
    if (dot == -1 || dot == path.length - 1) return '';
    return path.substring(dot + 1).toLowerCase();
  }
}

// ---------------------------------------------------------------------------
// Isolate message types
// ---------------------------------------------------------------------------

class _ScanRequest {
  const _ScanRequest({
    required this.rootPaths,
    required this.sendPort,
    required this.videoExtensions,
    required this.skipDirNames,
  });

  final List<String> rootPaths;
  final SendPort sendPort;
  final List<String> videoExtensions;
  final List<String> skipDirNames;
}

class _ScanProgress {
  const _ScanProgress({
    required this.videos,
    required this.totalFolders,
    required this.totalVideos,
    required this.storageUsedBytes,
  });

  final Map<String, List<LocalVideoEntry>> videos;
  final int totalFolders;
  final int totalVideos;
  final int storageUsedBytes;
}

class _ScanComplete {
  const _ScanComplete({
    required this.videos,
    required this.totalFolders,
    required this.totalVideos,
    required this.storageUsedBytes,
  });

  final Map<String, List<LocalVideoEntry>> videos;
  final int totalFolders;
  final int totalVideos;
  final int storageUsedBytes;
}
