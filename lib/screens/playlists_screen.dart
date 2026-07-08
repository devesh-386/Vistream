import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../models/db_models.dart';
import '../repositories/app_repositories.dart';
import '../services/playlist_service.dart';
import '../services/thumbnail_service.dart';
import '../services/ytdlp_service.dart';
import 'screen_shared.dart';
import 'screen_widgets.dart';

/// Which playlist source the page is showing.
enum PlaylistSection { local, youtube }

/// Opens the "Add to Playlist" dialog for a local video. Lists existing local
/// playlists to pick from, with an inline "create new" field. When no local
/// playlist exists yet, the create field is shown directly (no page switch).
///
/// [sourceKey] is the video's file path (the stable key stored per entry),
/// [title] its display name, and [thumbnail] an optional preview path.
Future<void> showAddToPlaylistDialog(
  BuildContext context, {
  required String sourceKey,
  required String title,
  String? thumbnail,
  PlaylistRepository? repo,
}) async {
  final repository = repo ?? PlaylistRepository();
  final existing = await repository.listAll(sourceType: PlaylistKind.local);
  if (!context.mounted) return;

  await showDialog<void>(
    context: context,
    builder: (context) => _AddToPlaylistDialog(
      repository: repository,
      existing: existing,
      sourceKey: sourceKey,
      title: title,
      thumbnail: thumbnail,
    ),
  );
}

class _AddToPlaylistDialog extends StatefulWidget {
  const _AddToPlaylistDialog({
    required this.repository,
    required this.existing,
    required this.sourceKey,
    required this.title,
    required this.thumbnail,
  });

  final PlaylistRepository repository;
  final List<PlaylistRow> existing;
  final String sourceKey;
  final String title;
  final String? thumbnail;

  @override
  State<_AddToPlaylistDialog> createState() => _AddToPlaylistDialogState();
}

class _AddToPlaylistDialogState extends State<_AddToPlaylistDialog> {
  int? _selectedId;
  bool _creatingNew = false;
  final _newNameController = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // No playlists yet → jump straight to the create field.
    _creatingNew = widget.existing.isEmpty;
    if (widget.existing.isNotEmpty) {
      _selectedId = widget.existing.first.id;
    }
  }

  @override
  void dispose() {
    _newNameController.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    setState(() => _busy = true);
    try {
      int playlistId;
      if (_creatingNew) {
        final name = _newNameController.text.trim();
        if (name.isEmpty) {
          setState(() => _busy = false);
          return;
        }
        final key = 'local:$name:${DateTime.now().millisecondsSinceEpoch}';
        playlistId =
            await widget.repository.createLocalPlaylist(name, syntheticKey: key);
      } else {
        playlistId = _selectedId!;
      }
      final added = await widget.repository.addVideoToPlaylist(
        playlistId,
        sourceKey: widget.sourceKey,
        title: widget.title,
        thumbnail: widget.thumbnail,
      );
      if (!mounted) return;
      Navigator.pop(context);
      showAppSnackBar(
        context,
        added ? 'Added to playlist' : 'Already in that playlist',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add to Playlist'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.existing.isNotEmpty && !_creatingNew) ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: ListView(
                  shrinkWrap: true,
                  children: widget.existing.map((p) {
                    final selected = p.id == _selectedId;
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: selected ? kPrimaryColor : null,
                      ),
                      title: Text(p.title),
                      subtitle: Text('${p.totalVideos ?? 0} videos'),
                      onTap: () => setState(() => _selectedId = p.id),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 4),
              TextButton.icon(
                onPressed: () => setState(() => _creatingNew = true),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Create New Playlist'),
              ),
            ] else ...[
              TextField(
                controller: _newNameController,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'New playlist name',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _confirm(),
              ),
              if (widget.existing.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(() => _creatingNew = false),
                    child: const Text('Back to existing'),
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _confirm,
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Add'),
        ),
      ],
    );
  }
}

/// A video queued for a bulk add — deliberately untyped-as-class (a record)
/// since it's just three fields carried from either a folder scan or a
/// multi-select in the library grid.
typedef PlaylistVideoRef = ({String sourceKey, String title, String? thumbnail});

/// Opens the "Add to Playlist" dialog for a batch of local videos at once —
/// used by "Add Folder to Playlist" and multi-select in the local library
/// grid. Same picker UI as [showAddToPlaylistDialog], but adds every video in
/// [videos] in one shot via [PlaylistRepository.addVideosToPlaylist].
Future<void> showBulkAddToPlaylistDialog(
  BuildContext context, {
  required List<PlaylistVideoRef> videos,
  PlaylistRepository? repo,
}) async {
  if (videos.isEmpty) return;
  final repository = repo ?? PlaylistRepository();
  final existing = await repository.listAll(sourceType: PlaylistKind.local);
  if (!context.mounted) return;

  await showDialog<void>(
    context: context,
    builder: (context) => _BulkAddToPlaylistDialog(
      repository: repository,
      existing: existing,
      videos: videos,
    ),
  );
}

class _BulkAddToPlaylistDialog extends StatefulWidget {
  const _BulkAddToPlaylistDialog({
    required this.repository,
    required this.existing,
    required this.videos,
  });

  final PlaylistRepository repository;
  final List<PlaylistRow> existing;
  final List<PlaylistVideoRef> videos;

  @override
  State<_BulkAddToPlaylistDialog> createState() => _BulkAddToPlaylistDialogState();
}

class _BulkAddToPlaylistDialogState extends State<_BulkAddToPlaylistDialog> {
  int? _selectedId;
  bool _creatingNew = false;
  final _newNameController = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _creatingNew = widget.existing.isEmpty;
    if (widget.existing.isNotEmpty) {
      _selectedId = widget.existing.first.id;
    }
  }

  @override
  void dispose() {
    _newNameController.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    setState(() => _busy = true);
    try {
      int playlistId;
      if (_creatingNew) {
        final name = _newNameController.text.trim();
        if (name.isEmpty) {
          setState(() => _busy = false);
          return;
        }
        final key = 'local:$name:${DateTime.now().millisecondsSinceEpoch}';
        playlistId =
            await widget.repository.createLocalPlaylist(name, syntheticKey: key);
      } else {
        playlistId = _selectedId!;
      }
      final added =
          await widget.repository.addVideosToPlaylist(playlistId, widget.videos);
      if (!mounted) return;
      Navigator.pop(context);
      final skipped = widget.videos.length - added;
      showAppSnackBar(
        context,
        skipped > 0
            ? 'Added $added videos ($skipped already in playlist)'
            : 'Added $added videos to playlist',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Add ${widget.videos.length} Videos to Playlist'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.existing.isNotEmpty && !_creatingNew) ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: ListView(
                  shrinkWrap: true,
                  children: widget.existing.map((p) {
                    final selected = p.id == _selectedId;
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: selected ? kPrimaryColor : null,
                      ),
                      title: Text(p.title),
                      subtitle: Text('${p.totalVideos ?? 0} videos'),
                      onTap: () => setState(() => _selectedId = p.id),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 4),
              TextButton.icon(
                onPressed: () => setState(() => _creatingNew = true),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Create New Playlist'),
              ),
            ] else ...[
              TextField(
                controller: _newNameController,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'New playlist name',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _confirm(),
              ),
              if (widget.existing.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(() => _creatingNew = false),
                    child: const Text('Back to existing'),
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _confirm,
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Add'),
        ),
      ],
    );
  }
}

/// Playlists hub: two tabs (Local / YouTube) sharing one page. The YouTube tab
/// imports playlists from a pasted URL; the Local tab lets the user create
/// named playlists. Tapping any playlist opens it in the full player with the
/// right-side playlist sidebar (via [onPlayPlaylist]).
class PlaylistsScreen extends StatefulWidget {
  const PlaylistsScreen({
    super.key,
    required this.onNavigate,
    this.onPlayPlaylist,
    this.playlistService,
    this.playlistRepo,
  });

  /// DesktopShell navigation (lets the user leave the Playlists page).
  final ValueChanged<int> onNavigate;

  /// Opens a stored playlist in the player as a queue with the sidebar,
  /// optionally starting at [startIndex].
  final void Function(PlaylistWithVideos data, {int startIndex})? onPlayPlaylist;

  final PlaylistService? playlistService;
  final PlaylistRepository? playlistRepo;

  @override
  State<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends State<PlaylistsScreen>
    with SingleTickerProviderStateMixin {
  late final PlaylistService _service;
  late final PlaylistRepository _repo;

  PlaylistSection _section = PlaylistSection.youtube;
  late AnimationController _sectionAnim;
  late Animation<double> _fadeAnim;

  final _urlController = TextEditingController();
  List<PlaylistRow> _youtubePlaylists = [];
  List<PlaylistRow> _localPlaylists = [];
  bool _loading = false;
  bool _importing = false;
  bool _addingFolder = false;
  String? _error;

  /// When non-null, the page shows that playlist's detail/manage view instead of
  /// the grid. Tapping a playlist opens it here (Play All / Remove / Move).
  PlaylistRow? _detailPlaylist;

  @override
  void initState() {
    super.initState();
    _service = widget.playlistService ?? PlaylistService();
    _repo = widget.playlistRepo ?? PlaylistRepository();
    _sectionAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _fadeAnim = CurvedAnimation(parent: _sectionAnim, curve: Curves.easeOut);
    _sectionAnim.forward();
    _loadPlaylists();
  }

  @override
  void dispose() {
    _urlController.dispose();
    _sectionAnim.dispose();
    super.dispose();
  }

  void _switchSection(PlaylistSection section) {
    if (section == _section) return;
    _sectionAnim.reverse().then((_) {
      if (!mounted) return;
      setState(() => _section = section);
      _sectionAnim.forward();
    });
  }

  Future<void> _loadPlaylists() async {
    setState(() => _loading = true);
    try {
      final yt = await _repo.listAll(sourceType: PlaylistKind.youtube);
      final local = await _repo.listAll(sourceType: PlaylistKind.local);
      if (!mounted) return;
      setState(() {
        _youtubePlaylists = yt;
        _localPlaylists = local;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to load playlists: $e';
        _loading = false;
      });
    }
  }

  Future<void> _importFromUrl() async {
    final url = _urlController.text.trim();
    if (url.isEmpty) return;

    // Instant validation — don't spawn yt-dlp for an obviously-wrong URL.
    final listId = extractPlaylistId(url);
    if (listId == null || listId.isEmpty) {
      setState(() => _error = "That doesn't look like a YouTube playlist URL.");
      return;
    }

    setState(() {
      _importing = true;
      _error = null;
    });

    // Live "patience" dialog: the streaming importer (one yt-dlp pass) reports
    // each video as it's discovered, so the count climbs while the user waits.
    final count = ValueNotifier<int>(0);
    String? title;
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ImportProgressDialog(count: count),
    ));

    void closeDialog() {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }

    try {
      await _service.importPlaylistStreaming(
        url,
        onPlaylistInfo: (pl) => title = pl.title,
        onVideo: (row, index) => count.value = index + 1,
      );
      closeDialog();
      _urlController.clear();
      await _loadPlaylists();
      if (mounted) {
        showAppSnackBar(
          context,
          'Imported "${title ?? 'playlist'}" (${count.value} videos)',
        );
      }
    } on PlaylistException catch (e) {
      closeDialog();
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      closeDialog();
      if (mounted) setState(() => _error = 'Import failed: $e');
    } finally {
      count.dispose();
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _createLocalPlaylist() async {
    final name = await _promptPlaylistName();
    if (name == null || name.trim().isEmpty) return;
    final key = 'local:${name.trim()}:${DateTime.now().millisecondsSinceEpoch}';
    await _repo.createLocalPlaylist(name.trim(), syntheticKey: key);
    await _loadPlaylists();
    if (mounted) showAppSnackBar(context, 'Playlist "${name.trim()}" created');
  }

  /// Video extensions to include when walking a chosen folder (mirrors
  /// RealLocalVideoScanService's list; kept local since that one's private).
  static const _videoExtensions = <String>{
    'mp4', 'mkv', 'avi', 'mov', 'webm', 'flv', 'wmv',
    'm4v', 'mpg', 'mpeg', '3gp', 'ogv', 'vob',
    'mts', 'm2ts', 'divx', 'asf', 'rm', 'rmvb',
  };
  static const _minVideoFileSizeBytes = 100 * 1024;

  /// Recursively walks [rootPath] for video files — unlike
  /// `LocalVideoScanService.getVideosInFolder` (top-level only), this is what
  /// "Add Folder to Playlist" needs so a library organized as
  /// `Movies/<Title>/<file>` still picks up every video underneath.
  Future<List<PlaylistVideoRef>> _scanFolderRecursive(String rootPath) async {
    final refs = <PlaylistVideoRef>[];
    final dir = Directory(rootPath);
    if (!dir.existsSync()) return refs;
    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final ext = p.extension(entity.path).replaceFirst('.', '').toLowerCase();
        if (!_videoExtensions.contains(ext)) continue;
        try {
          if (await entity.length() < _minVideoFileSizeBytes) continue;
        } catch (_) {
          continue;
        }
        refs.add((
          sourceKey: entity.path,
          title: p.basenameWithoutExtension(entity.path),
          thumbnail: null,
        ));
      }
    } catch (_) {
      // Permission errors etc. on individual subfolders — return what we got.
    }
    return refs;
  }

  /// Opens a native folder browser out-of-process via PowerShell (the
  /// in-process file_selector picker crashes the Flutter engine on this
  /// build — same reason `_loadExternalSubtitle` in player_screen.dart uses
  /// the same approach), then adds every video found anywhere under the
  /// chosen folder (including subfolders) to a playlist in one shot.
  Future<void> _addFolderToPlaylist() async {
    if (_addingFolder) return;
    setState(() => _addingFolder = true);
    try {
      String path = '';
      try {
        // Backstop only — the user can browse as long as they want; this
        // guards against the picker process itself deadlocking rather than
        // rushing a slow human.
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
$d = New-Object System.Windows.Forms.FolderBrowserDialog
$d.Description = "Select a folder to add to a playlist"
$result = $d.ShowDialog($owner)
$owner.Close()
if ($result -eq [System.Windows.Forms.DialogResult]::OK) { [Console]::Out.Write($d.SelectedPath) }
''',
        ]).timeout(const Duration(minutes: 10));
        if (result.exitCode != 0) {
          // Non-zero exit with empty output means the script itself failed
          // (e.g. execution policy blocked) — distinct from the user simply
          // clicking Cancel, which exits 0 with no output.
          debugPrint('[PlaylistsScreen] Folder picker exited ${result.exitCode}: ${result.stderr}');
          if (mounted) {
            showAppSnackBar(context, 'Folder picker failed to open — check PowerShell script execution is allowed');
          }
          return;
        }
        path = result.stdout.toString().trim();
      } on TimeoutException {
        debugPrint('[PlaylistsScreen] Folder picker timed out');
        if (mounted) showAppSnackBar(context, 'Folder picker timed out');
        return;
      } catch (e) {
        debugPrint('[PlaylistsScreen] Folder picker error: $e');
        if (mounted) showAppSnackBar(context, 'Could not open folder picker');
        return;
      }
      if (path.isEmpty || !mounted) return;

      final refs = await _scanFolderRecursive(path);
      if (!mounted) return;
      if (refs.isEmpty) {
        showAppSnackBar(context, 'No video files found in that folder or its subfolders');
        return;
      }

      await showBulkAddToPlaylistDialog(context, videos: refs, repo: _repo);
      await _loadPlaylists();
    } finally {
      if (mounted) setState(() => _addingFolder = false);
    }
  }

  Future<String?> _promptPlaylistName() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New Playlist'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Playlist name',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }

  /// Opens the playlist's detail/manage view (Play All / Remove / Move). Empty
  /// playlists open too, so the user can see and manage them.
  void _openPlaylist(PlaylistRow playlist) {
    setState(() => _detailPlaylist = playlist);
  }

  Future<void> _deletePlaylist(PlaylistRow playlist) async {
    await _service.deletePlaylist(playlist.id!);
    await _loadPlaylists();
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detailPlaylist;
    return DesktopShell(
      selectedIndex: 4,
      onNavigate: widget.onNavigate,
      onRefresh: detail == null ? _loadPlaylists : null,
      child: detail == null
          ? _buildGrid()
          : _PlaylistDetailView(
              key: ValueKey(detail.id),
              playlist: detail,
              repo: _repo,
              onBack: () {
                setState(() => _detailPlaylist = null);
                _loadPlaylists();
              },
              onPlay: (data, index) =>
                  widget.onPlayPlaylist?.call(data, startIndex: index),
              onChanged: _loadPlaylists,
            ),
    );
  }

  Widget _buildGrid() {
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 28, 32, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SectionHeader(
                  title: 'Playlists',
                  subtitle: 'Import YouTube playlists or build your own',
                ),
                const SizedBox(height: 20),
                _PlaylistSectionSelector(
                  selected: _section,
                  onChanged: _switchSection,
                ),
                const SizedBox(height: 20),
                if (_error != null) ...[
                  _ErrorBanner(message: _error!),
                  const SizedBox(height: 16),
                ],
                FadeTransition(
                  opacity: _fadeAnim,
                  child: _section == PlaylistSection.youtube
                      ? _buildYoutubeTab()
                      : _buildLocalTab(),
                ),
                const SizedBox(height: 32),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildYoutubeTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _UrlInputBar(
          controller: _urlController,
          busy: _importing,
          hintText: 'Paste a YouTube playlist URL to add it',
          buttonLabel: 'Add Playlist',
          onSubmit: _importFromUrl,
        ),
        const SizedBox(height: 24),
        _PlaylistGrid(
          playlists: _youtubePlaylists,
          loading: _loading,
          emptyIcon: Icons.playlist_play_outlined,
          emptyTitle: 'No YouTube playlists yet',
          emptySubtitle: 'Paste a playlist URL above to import one.',
          onOpen: _openPlaylist,
          onDelete: _deletePlaylist,
        ),
      ],
    );
  }

  Widget _buildLocalTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: _createLocalPlaylist,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Create Playlist'),
            ),
            OutlinedButton.icon(
              onPressed: _addingFolder ? null : _addFolderToPlaylist,
              icon: _addingFolder
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.create_new_folder_outlined, size: 18),
              label: const Text('Add Folder to Playlist'),
            ),
          ],
        ),
        const SizedBox(height: 24),
        _PlaylistGrid(
          playlists: _localPlaylists,
          loading: _loading,
          emptyIcon: Icons.library_add_outlined,
          emptyTitle: 'No local playlists yet',
          emptySubtitle:
              'Create one above, then use "Add to Playlist" on any local video.',
          onOpen: _openPlaylist,
          onDelete: _deletePlaylist,
        ),
      ],
    );
  }
}

/// Blocking "please wait" dialog shown while a playlist streams in. The video
/// count climbs live as yt-dlp discovers each entry.
class _ImportProgressDialog extends StatelessWidget {
  const _ImportProgressDialog({required this.count});

  final ValueListenable<int> count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      content: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
          const SizedBox(width: 18),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Fetching playlist…',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                ValueListenableBuilder<int>(
                  valueListenable: count,
                  builder: (_, n, __) => Text(
                    n == 0 ? 'Contacting YouTube…' : '$n videos found',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'This can take a few seconds for large playlists.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// URL input bar (compact, used for "Add Playlist")
// ---------------------------------------------------------------------------
class _UrlInputBar extends StatelessWidget {
  const _UrlInputBar({
    required this.controller,
    required this.busy,
    required this.hintText,
    required this.buttonLabel,
    required this.onSubmit,
  });

  final TextEditingController controller;
  final bool busy;
  final String hintText;
  final String buttonLabel;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: kCardFill(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(Icons.link, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: controller,
              enabled: !busy,
              decoration: InputDecoration(
                hintText: hintText,
                border: InputBorder.none,
              ),
              onSubmitted: (_) => onSubmit(),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton.icon(
            onPressed: busy ? null : onSubmit,
            icon: busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add, size: 18),
            label: Text(busy ? 'Importing…' : buttonLabel),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Playlist grid + card
// ---------------------------------------------------------------------------
class _PlaylistGrid extends StatelessWidget {
  const _PlaylistGrid({
    required this.playlists,
    required this.loading,
    required this.emptyIcon,
    required this.emptyTitle,
    required this.emptySubtitle,
    required this.onOpen,
    required this.onDelete,
  });

  final List<PlaylistRow> playlists;
  final bool loading;
  final IconData emptyIcon;
  final String emptyTitle;
  final String emptySubtitle;
  final ValueChanged<PlaylistRow> onOpen;
  final ValueChanged<PlaylistRow> onDelete;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (playlists.isEmpty) {
      return EmptyStateView(
        title: emptyTitle,
        subtitle: emptySubtitle,
        icon: emptyIcon,
      );
    }
    return Wrap(
      spacing: 16,
      runSpacing: 16,
      children: playlists
          .map((p) => _PlaylistCard(
                playlist: p,
                onOpen: () => onOpen(p),
                onDelete: () => onDelete(p),
              ))
          .toList(),
    );
  }
}

class _PlaylistCard extends StatelessWidget {
  const _PlaylistCard({
    required this.playlist,
    required this.onOpen,
    required this.onDelete,
  });

  final PlaylistRow playlist;
  final VoidCallback onOpen;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final thumb = playlist.thumbnail;
    return SizedBox(
      width: 260,
      child: Material(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    (thumb == null || thumb.isEmpty) && playlist.isLocal
                        ? _LocalPlaylistCover(playlistId: playlist.id!)
                        : ThumbnailImage(
                            thumbnailPath: thumb,
                            fallbackIcon: Icons.playlist_play,
                            iconSize: 40,
                          ),
                    Positioned(
                      right: 8,
                      top: 8,
                      child: _DeleteButton(onDelete: onDelete),
                    ),
                    Positioned(
                      left: 8,
                      bottom: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.playlist_play,
                                size: 14, color: Colors.white),
                            const SizedBox(width: 4),
                            Text(
                              '${playlist.totalVideos ?? 0}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  playlist.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Fallback cover for local playlists whose `thumbnail` column is empty.
/// Local playlist covers are normally set FIFO from the first video added
/// ([PlaylistRepository.addVideoToPlaylist]), but local video thumbnails are
/// generated lazily rather than stored at scan time, so that first-add often
/// has nothing to store. This resolves the head video's own thumbnail live
/// via [ThumbnailService], same as the per-row fallback used inside an open
/// playlist ([_PlaylistVideoThumbnail]).
class _LocalPlaylistCover extends StatelessWidget {
  const _LocalPlaylistCover({required this.playlistId});

  final int playlistId;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: PlaylistRepository().firstVideoSourceKey(playlistId),
      builder: (context, snapshot) {
        final path = snapshot.data;
        if (path == null || path.isEmpty) {
          return const ThumbnailImage(
            thumbnailPath: null,
            fallbackIcon: Icons.playlist_play,
            iconSize: 40,
          );
        }
        return FutureBuilder<String?>(
          future: ThumbnailService().getThumbnail(path),
          builder: (context, thumbSnapshot) => ThumbnailImage(
            thumbnailPath: thumbSnapshot.data,
            fallbackIcon: Icons.playlist_play,
            iconSize: 40,
          ),
        );
      },
    );
  }
}

class _DeleteButton extends StatelessWidget {
  const _DeleteButton({required this.onDelete});
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.55),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () async {
          final ok = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Delete Playlist?'),
              content: const Text(
                  'This removes the playlist from ViStream. The videos stay on YouTube / your disk.'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Delete'),
                ),
              ],
            ),
          );
          if (ok == true) onDelete();
        },
        child: const Padding(
          padding: EdgeInsets.all(6),
          child: Icon(Icons.delete_outline, size: 18, color: Colors.white),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Playlist detail / manage view (Play All, per-video Play / Remove / Move)
// ---------------------------------------------------------------------------
class _PlaylistDetailView extends StatefulWidget {
  const _PlaylistDetailView({
    super.key,
    required this.playlist,
    required this.repo,
    required this.onBack,
    required this.onPlay,
    required this.onChanged,
  });

  final PlaylistRow playlist;
  final PlaylistRepository repo;
  final VoidCallback onBack;
  final void Function(PlaylistWithVideos data, int index) onPlay;

  /// Called after a remove/move so the parent grid (covers, counts) refreshes.
  final VoidCallback onChanged;

  @override
  State<_PlaylistDetailView> createState() => _PlaylistDetailViewState();
}

class _PlaylistDetailViewState extends State<_PlaylistDetailView> {
  PlaylistWithVideos? _data;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final data = await widget.repo.getPlaylistWithVideos(widget.playlist.id!);
    if (!mounted) return;
    setState(() {
      _data = data;
      _loading = false;
    });
    _prewarmFirstVideos(data);
  }

  /// Resolving a YouTube URL costs ~8s, so a lazy resolve on tap makes the first
  /// play feel slow — History replays are instant only because they're already
  /// cached. Resolves are network-bound and parallelize for free, so warm the
  /// first few entries' stream URLs in the background the moment the list shows;
  /// by the time the user taps Play, they're cached and play instantly.
  void _prewarmFirstVideos(PlaylistWithVideos? data) {
    if (data == null) return;
    for (final v in data.videos.take(4)) {
      final key = v.youtubeVideoId;
      // Local entries store a filesystem path; only YouTube ids need resolving.
      if (key.contains(r'\') || key.contains('/')) continue;
      YtDlpService.prefetch('https://www.youtube.com/watch?v=$key');
    }
  }

  Future<void> _remove(PlaylistVideoRow v) async {
    await widget.repo.removeVideoFromPlaylist(widget.playlist.id!, v.id!);
    await _load();
    widget.onChanged();
    if (mounted) showAppSnackBar(context, 'Removed from playlist');
  }

  Future<void> _move(PlaylistVideoRow v) async {
    final targets =
        (await widget.repo.listAll(sourceType: widget.playlist.sourceType))
            .where((p) => p.id != widget.playlist.id)
            .toList();
    if (!mounted) return;
    if (targets.isEmpty) {
      showAppSnackBar(
          context, 'No other playlists to move to. Create one first.');
      return;
    }
    final chosen = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Move to playlist'),
        children: targets
            .map((p) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, p.id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(p.title),
                  ),
                ))
            .toList(),
      ),
    );
    if (chosen == null) return;
    await widget.repo.moveVideoToPlaylist(
      fromPlaylistId: widget.playlist.id!,
      toPlaylistId: chosen,
      videoRowId: v.id!,
    );
    await _load();
    widget.onChanged();
    if (mounted) showAppSnackBar(context, 'Moved to playlist');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = _data;
    final videos = data?.videos ?? const <PlaylistVideoRow>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 32, 0),
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.arrow_back),
                tooltip: 'Back to Playlists',
                onPressed: widget.onBack,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.playlist.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      '${videos.length} videos',
                      style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: (data != null && videos.isNotEmpty)
                    ? () => widget.onPlay(data, 0)
                    : null,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Play All'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : videos.isEmpty
                  ? const EmptyStateView(
                      title: 'No videos in this playlist',
                      subtitle:
                          'Use "Add to Playlist" on any local video to add it here.',
                      icon: Icons.playlist_add,
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(32, 0, 32, 32),
                      itemCount: videos.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, i) {
                        final v = videos[i];
                        return _PlaylistVideoTile(
                          index: i,
                          video: v,
                          onPlay: () {
                            if (data != null) widget.onPlay(data, i);
                          },
                          onRemove: () => _remove(v),
                          onMove: () => _move(v),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}

class _PlaylistVideoTile extends StatelessWidget {
  const _PlaylistVideoTile({
    required this.index,
    required this.video,
    required this.onPlay,
    required this.onRemove,
    required this.onMove,
  });

  final int index;
  final PlaylistVideoRow video;
  final VoidCallback onPlay;
  final VoidCallback onRemove;
  final VoidCallback onMove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: kCardFill(context),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPlay,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: Text(
                  '${index + 1}',
                  style: theme.textTheme.labelMedium
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 120,
                  height: 68,
                  child: _PlaylistVideoThumbnail(video: video),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  video.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge
                      ?.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.play_arrow),
                tooltip: 'Play',
                onPressed: onPlay,
              ),
              PopupMenuButton<String>(
                tooltip: 'More',
                onSelected: (value) {
                  if (value == 'remove') onRemove();
                  if (value == 'move') onMove();
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: 'move',
                    child: Row(children: [
                      Icon(Icons.drive_file_move_outline, size: 18),
                      SizedBox(width: 10),
                      Text('Move to playlist'),
                    ]),
                  ),
                  PopupMenuItem(
                    value: 'remove',
                    child: Row(children: [
                      Icon(Icons.delete_outline, size: 18),
                      SizedBox(width: 10),
                      Text('Remove'),
                    ]),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Thumbnail for a playlist entry that always shows the *video's own* artwork,
/// never a playlist-level cover (Task 18). For local entries whose stored
/// thumbnail is missing, it resolves the real per-file thumbnail live from the
/// ThumbnailService so the original video thumbnail is preserved.
class _PlaylistVideoThumbnail extends StatelessWidget {
  const _PlaylistVideoThumbnail({required this.video});

  final PlaylistVideoRow video;

  bool get _isLocal =>
      video.youtubeVideoId.contains(r'\') || video.youtubeVideoId.contains('/');

  @override
  Widget build(BuildContext context) {
    final stored = video.thumbnail;
    if (stored != null && stored.isNotEmpty) {
      return ThumbnailImage(
        thumbnailPath: stored,
        fallbackIcon: Icons.movie_outlined,
        iconSize: 24,
      );
    }
    // No stored thumbnail. For local files, generate/look up the video's own
    // thumbnail from its path so the entry keeps its real artwork.
    if (_isLocal) {
      return FutureBuilder<String?>(
        future: ThumbnailService().getThumbnail(video.youtubeVideoId),
        builder: (context, snapshot) => ThumbnailImage(
          thumbnailPath: snapshot.data,
          fallbackIcon: Icons.movie_outlined,
          iconSize: 24,
        ),
      );
    }
    return ThumbnailImage(
      thumbnailPath: stored,
      fallbackIcon: Icons.movie_outlined,
      iconSize: 24,
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: theme.colorScheme.error, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Section selector (Local | YouTube) — mirrors HomeScreen's selector style.
// ---------------------------------------------------------------------------
class _PlaylistSectionSelector extends StatelessWidget {
  const _PlaylistSectionSelector({
    required this.selected,
    required this.onChanged,
  });

  final PlaylistSection selected;
  final ValueChanged<PlaylistSection> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _PlaylistTab(
            icon: Icons.smart_display_outlined,
            activeIcon: Icons.smart_display,
            label: 'YouTube Playlists',
            isSelected: selected == PlaylistSection.youtube,
            onTap: () => onChanged(PlaylistSection.youtube),
          ),
          const SizedBox(width: 6),
          _PlaylistTab(
            icon: Icons.folder_copy_outlined,
            activeIcon: Icons.folder_copy,
            label: 'Local Playlists',
            isSelected: selected == PlaylistSection.local,
            onTap: () => onChanged(PlaylistSection.local),
          ),
        ],
      ),
    );
  }
}

class _PlaylistTab extends StatefulWidget {
  const _PlaylistTab({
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
  State<_PlaylistTab> createState() => _PlaylistTabState();
}

class _PlaylistTabState extends State<_PlaylistTab> {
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
                  color: sel ? Colors.white : theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                widget.label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: sel ? Colors.white : theme.colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
