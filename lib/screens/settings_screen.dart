import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../models/playback_settings.dart';
import '../services/ytdlp_service.dart';
import 'screen_shared.dart';
import 'screen_widgets.dart';

/// Desktop settings interface for appearance, playback, library, and storage.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.onNavigate,
    required this.themeMode,
    required this.onThemeModeChanged,
    required this.playbackSettings,
    required this.onPlaybackSettingsChanged,
    required this.scanService,
    this.favoriteCount = 0,
    this.recentlyPlayedCount = 0,
    this.watchLaterCount = 0,
    this.onClearHistory,
    this.onRefresh,
  });

  final ValueChanged<int> onNavigate;
  final AppThemeMode themeMode;
  final ValueChanged<AppThemeMode> onThemeModeChanged;
  final PlaybackSettings playbackSettings;
  final ValueChanged<PlaybackSettings> onPlaybackSettingsChanged;
  final LocalVideoScanService scanService;
  final int favoriteCount;
  final int recentlyPlayedCount;
  final int watchLaterCount;
  final VoidCallback? onClearHistory;
  final VoidCallback? onRefresh;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _isScanning = false;
  int _totalVideoCount = 0;

  @override
  void initState() {
    super.initState();
    _loadVideoCount();
  }

  Future<void> _loadVideoCount() async {
    final result = await widget.scanService.getAllVideos(offset: 0, limit: 1);
    if (mounted) {
      setState(() => _totalVideoCount = result.totalCount);
    }
  }

  Future<void> _scanLibrary() async {
    setState(() => _isScanning = true);
    await widget.scanService.scanDefaultLocations();
    if (!mounted) return;
    await _loadVideoCount();
    if (!mounted) return;
    setState(() => _isScanning = false);
    showAppSnackBar(context, 'Library scan completed');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return DesktopShell(
      selectedIndex: 5,
      onNavigate: widget.onNavigate,
      onRefresh: widget.onRefresh,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Settings',
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Customize your video player experience',
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 32),
            LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth > 900;

                if (isWide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          children: [
                            _AppearanceSection(
                              themeMode: widget.themeMode,
                              onThemeModeChanged: widget.onThemeModeChanged,
                            ),
                            const SizedBox(height: 20),
                            _PlaybackSection(
                              playbackSettings: widget.playbackSettings,
                              onSettingsChanged: widget.onPlaybackSettingsChanged,
                            ),
                            const SizedBox(height: 20),
                            _SubtitlesSection(
                              playbackSettings: widget.playbackSettings,
                              onSettingsChanged: widget.onPlaybackSettingsChanged,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 20),
                      Expanded(
                        child: Column(
                          children: [
                            _LibrarySection(
                              isScanning: _isScanning,
                              onScanLibrary: _scanLibrary,
                              totalVideos: _totalVideoCount,
                              favoriteCount: widget.favoriteCount,
                              recentlyPlayedCount: widget.recentlyPlayedCount,
                              watchLaterCount: widget.watchLaterCount,
                              onClearHistory: widget.onClearHistory,
                            ),
                            const SizedBox(height: 20),
                            const _ControlGuideSection(),
                            const SizedBox(height: 20),
                            const _AboutSection(),
                          ],
                        ),
                      ),
                    ],
                  );
                }

                return Column(
                  children: [
                    _AppearanceSection(
                      themeMode: widget.themeMode,
                      onThemeModeChanged: widget.onThemeModeChanged,
                    ),
                    const SizedBox(height: 20),
                    _PlaybackSection(
                      playbackSettings: widget.playbackSettings,
                      onSettingsChanged: widget.onPlaybackSettingsChanged,
                    ),
                    const SizedBox(height: 20),
                    _SubtitlesSection(
                      playbackSettings: widget.playbackSettings,
                      onSettingsChanged: widget.onPlaybackSettingsChanged,
                    ),
                    const SizedBox(height: 20),
                    _LibrarySection(
                      isScanning: _isScanning,
                      onScanLibrary: _scanLibrary,
                      totalVideos: _totalVideoCount,
                      favoriteCount: widget.favoriteCount,
                      recentlyPlayedCount: widget.recentlyPlayedCount,
                      watchLaterCount: widget.watchLaterCount,
                      onClearHistory: widget.onClearHistory,
                    ),
                    const SizedBox(height: 20),
                    const _ControlGuideSection(),
                    const SizedBox(height: 20),
                    const _AboutSection(),
                  ],
                );
              },
            ),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }
}

class _AppearanceSection extends StatelessWidget {
  const _AppearanceSection({
    required this.themeMode,
    required this.onThemeModeChanged,
  });

  final AppThemeMode themeMode;
  final ValueChanged<AppThemeMode> onThemeModeChanged;

  @override
  Widget build(BuildContext context) {
    return _SettingsSection(
      title: 'Appearance',
      icon: Icons.palette_outlined,
      child: Column(
        children: AppThemeMode.values.map((mode) {
          return _ThemeOptionTile(
            mode: mode,
            groupValue: themeMode,
            onTap: () => onThemeModeChanged(mode),
          );
        }).toList(),
      ),
    );
  }
}

class _ThemeOptionTile extends StatefulWidget {
  const _ThemeOptionTile({
    required this.mode,
    required this.groupValue,
    required this.onTap,
  });

  final AppThemeMode mode;
  final AppThemeMode groupValue;
  final VoidCallback onTap;

  @override
  State<_ThemeOptionTile> createState() => _ThemeOptionTileState();
}

class _ThemeOptionTileState extends State<_ThemeOptionTile> {
  bool _hovered = false;

  IconData get _icon {
    switch (widget.mode) {
      case AppThemeMode.system:
        return Icons.brightness_auto_outlined;
      case AppThemeMode.light:
        return Icons.light_mode_outlined;
      case AppThemeMode.dark:
        return Icons.dark_mode_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selected = widget.mode == widget.groupValue;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: selected
              ? kPrimaryColor.withValues(alpha: 0.1)
              : _hovered
                  ? theme.colorScheme.onSurface.withValues(alpha: 0.04)
                  : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? kPrimaryColor.withValues(alpha: 0.4)
                : theme.dividerColor.withValues(alpha: 0.3),
          ),
        ),
        child: ListTile(
          onTap: widget.onTap,
          leading: Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? kPrimaryColor : Colors.grey,
                width: 2,
              ),
            ),
            child: selected
                ? Center(
                    child: Container(
                      width: 10,
                      height: 10,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: kPrimaryColor,
                      ),
                    ),
                  )
                : null,
          ),
          title: Row(
            children: [
              Icon(_icon, size: 20, color: selected ? kPrimaryColor : null),
              const SizedBox(width: 12),
              Text(widget.mode.label),
            ],
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }
}

class _PlaybackSection extends StatelessWidget {
  const _PlaybackSection({
    required this.playbackSettings,
    required this.onSettingsChanged,
  });

  final PlaybackSettings playbackSettings;
  final ValueChanged<PlaybackSettings> onSettingsChanged;

  @override
  Widget build(BuildContext context) {
    return _SettingsSection(
      title: 'Playback Settings',
      icon: Icons.play_circle_outline,
      child: Column(
        children: [
          _SettingsSwitch(
            title: 'Auto Resume Playback',
            value: playbackSettings.autoResume,
            onChanged: (v) => onSettingsChanged(
              playbackSettings.copyWith(autoResume: v),
            ),
          ),
          _SettingsSwitch(
            title: 'Remember Volume',
            value: playbackSettings.rememberVolume,
            onChanged: (v) => onSettingsChanged(
              playbackSettings.copyWith(rememberVolume: v),
            ),
          ),
          _SettingsSwitch(
            title: 'Remember Brightness',
            value: playbackSettings.rememberBrightness,
            onChanged: (v) => onSettingsChanged(
              playbackSettings.copyWith(rememberBrightness: v),
            ),
          ),
          // Default Playback Speed setting removed (Task 9): every video starts
          // at 1x and speed is adjusted from the player itself. The internal
          // defaultSpeed remains pinned to 1.0.
          _SettingsSwitch(
            title: 'Enable Keyboard Shortcuts',
            value: playbackSettings.keyboardShortcuts,
            onChanged: (v) => onSettingsChanged(
              playbackSettings.copyWith(keyboardShortcuts: v),
            ),
          ),
          _SettingsSwitch(
            title: 'Show Shortcut Hints on Hover',
            value: playbackSettings.showShortcutHints,
            onChanged: (v) => onSettingsChanged(
              playbackSettings.copyWith(showShortcutHints: v),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => showKeyboardShortcutsDialog(context),
              icon: const Icon(Icons.keyboard_outlined, size: 18),
              label: const Text('View Keyboard Shortcuts'),
            ),
          ),
          _SettingsSwitch(
            title: 'Enable Hardware Acceleration',
            value: playbackSettings.hardwareAcceleration,
            onChanged: (v) => onSettingsChanged(
              playbackSettings.copyWith(hardwareAcceleration: v),
            ),
          ),
        ],
      ),
    );
  }
}

class _SubtitlesSection extends StatefulWidget {
  const _SubtitlesSection({
    required this.playbackSettings,
    required this.onSettingsChanged,
  });

  final PlaybackSettings playbackSettings;
  final ValueChanged<PlaybackSettings> onSettingsChanged;

  @override
  State<_SubtitlesSection> createState() => _SubtitlesSectionState();
}

class _SubtitlesSectionState extends State<_SubtitlesSection> {
  late final TextEditingController _keyCtrl;

  @override
  void initState() {
    super.initState();
    _keyCtrl = TextEditingController(
      text: widget.playbackSettings.openSubtitlesApiKey ?? '',
    );
  }

  @override
  void dispose() {
    _keyCtrl.dispose();
    super.dispose();
  }

  void _saveKey() {
    widget.onSettingsChanged(
      widget.playbackSettings.copyWith(
        openSubtitlesApiKey: _keyCtrl.text.trim(),
      ),
    );
    showAppSnackBar(context, 'OpenSubtitles key saved');
  }

  void _openGuide() {
    showDialog<void>(
      context: context,
      builder: (ctx) => const _OpenSubtitlesKeyGuideDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return _SettingsSection(
      title: 'Online Subtitles',
      icon: Icons.subtitles_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'OpenSubtitles API key',
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _keyCtrl,
            obscureText: true,
            decoration: InputDecoration(
              hintText: 'Paste your free key here',
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              suffixIcon: IconButton(
                icon: const Icon(Icons.save_outlined, size: 18),
                tooltip: 'Save',
                onPressed: _saveKey,
              ),
            ),
            onSubmitted: (_) => _saveKey(),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: _openGuide,
            icon: const Icon(Icons.help_outline, size: 16),
            label: const Text('How to get a free key →'),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              foregroundColor: kPrimaryColor,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Without a key, subtitle search still works but uses a rate-limited '
            'legacy endpoint.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
      ),
    );
  }
}

/// Step-by-step modal for grabbing a free OpenSubtitles.com API key — mirrors
/// the "How to get a free key" guide used for the Gemini key in the Fitness
/// AI app's Settings screen.
class _OpenSubtitlesKeyGuideDialog extends StatelessWidget {
  const _OpenSubtitlesKeyGuideDialog();

  static const _steps = [
    'Tap "Open OpenSubtitles" below.',
    'Sign in or create a free account.',
    'Go to Consumers → "New API Consumer".',
    'Give it any name (e.g. "ViStream") and submit.',
    'Copy the API Key shown on the consumer page.',
    'Come back here and paste it in the API key box.',
  ];

  Future<void> _openBrowser(BuildContext context) async {
    try {
      await Process.run('cmd', ['/c', 'start', '', 'https://www.opensubtitles.com/en/consumers']);
    } catch (_) {
      if (context.mounted) {
        showAppSnackBar(context, "Couldn't open the browser — visit opensubtitles.com/en/consumers manually.");
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.grey[900],
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Get your free OpenSubtitles key',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                "It's 100% free — no card, no charges. Takes about a minute.",
                style: TextStyle(color: Colors.white54, fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 16),
              ..._steps.asMap().entries.map((entry) {
                final i = entry.key;
                final step = entry.value;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 22,
                        height: 22,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: kPrimaryColor.withValues(alpha: 0.15),
                          shape: BoxShape.circle,
                        ),
                        child: Text(
                          '${i + 1}',
                          style: const TextStyle(
                            color: kPrimaryColor,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          step,
                          style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.4),
                        ),
                      ),
                    ],
                  ),
                );
              }),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => _openBrowser(context),
                  icon: const Icon(Icons.open_in_new, size: 16),
                  label: const Text('Open OpenSubtitles'),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.center,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Done', style: TextStyle(color: Colors.white54)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LibrarySection extends StatelessWidget {
  const _LibrarySection({
    required this.isScanning,
    required this.onScanLibrary,
    this.totalVideos = 0,
    this.favoriteCount = 0,
    this.recentlyPlayedCount = 0,
    this.watchLaterCount = 0,
    this.onClearHistory,
  });

  final bool isScanning;
  final VoidCallback onScanLibrary;
  final int totalVideos;
  final int favoriteCount;
  final int recentlyPlayedCount;
  final int watchLaterCount;
  final VoidCallback? onClearHistory;

  @override
  Widget build(BuildContext context) {
    return _SettingsSection(
      title: 'Library Settings',
      icon: Icons.video_library_outlined,
      child: Column(
        children: [
          _SettingsStatRow(
            label: 'Total Videos',
            value: '$totalVideos',
          ),
          _SettingsStatRow(
            label: 'Favorite Videos',
            value: '$favoriteCount',
          ),
          _SettingsStatRow(
            label: 'Recently Played Videos',
            value: '$recentlyPlayedCount',
          ),
          _SettingsStatRow(
            label: 'Watch Later Videos',
            value: '$watchLaterCount',
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: isScanning ? null : onScanLibrary,
                icon: isScanning
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync),
                label: Text(isScanning ? 'Scanning...' : 'Scan Library Again'),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  onClearHistory?.call();
                  showAppSnackBar(context, 'Playback history cleared');
                },
                icon: const Icon(Icons.history),
                label: const Text('Clear History'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}


class _ControlGuideSection extends StatefulWidget {
  const _ControlGuideSection();

  @override
  State<_ControlGuideSection> createState() => _ControlGuideSectionState();
}

class _ControlGuideSectionState extends State<_ControlGuideSection> {
  bool _showKeyboardGuide = false;
  bool _showTroubleshooting = false;

  @override
  Widget build(BuildContext context) {
    return _SettingsSection(
      title: 'Controls & Troubleshooting',
      icon: Icons.help_outline,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Keyboard Shortcuts Tile
          _ExpandableTile(
            title: 'Keyboard Shortcuts',
            icon: Icons.keyboard_outlined,
            isExpanded: _showKeyboardGuide,
            onTap: () =>
                setState(() => _showKeyboardGuide = !_showKeyboardGuide),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _ShortcutRow(keys: 'Space', action: 'Play / Pause'),
                _ShortcutRow(keys: '← / →', action: 'Seek backward / forward 10s'),
                _ShortcutRow(keys: '↑ / ↓', action: 'Volume +5% / -5%'),
                _ShortcutRow(keys: 'Ctrl+← / →', action: 'Previous / Next video'),
                _ShortcutRow(keys: 'F', action: 'Fullscreen'),
                _ShortcutRow(keys: 'M', action: 'Mute / Unmute'),
                _ShortcutRow(keys: 'Shift+> / <', action: 'Speed up / down'),
                _ShortcutRow(keys: 'Escape', action: 'Exit fullscreen'),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // Troubleshooting Tile
          _ExpandableTile(
            title: 'URL & Streaming Issues',
            icon: Icons.error_outline,
            isExpanded: _showTroubleshooting,
            onTap: () => setState(
                () => _showTroubleshooting = !_showTroubleshooting),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _TroubleshootItem(
                  issue: 'Video takes too long to load',
                  solutions: [
                    'Check your internet connection — playback adapts to your speed and buffers ~15s automatically',
                    'Try a different URL or platform (YouTube, Instagram, etc.)',
                    'Wait 30 seconds for resolution to complete',
                    'Tap the video again to retry',
                  ],
                ),
                const SizedBox(height: 12),
                _TroubleshootItem(
                  issue: 'Video won\'t play or shows black screen',
                  solutions: [
                    'Your device may not support this video codec (try H.264 video)',
                    'Try a different URL or resolution',
                    'Clear the cache (see below) and try again',
                  ],
                ),
                const SizedBox(height: 12),
                _TroubleshootItem(
                  issue: 'Metadata (title/thumbnail) not showing',
                  solutions: [
                    'Click "Watch Later" to force fetch metadata',
                    'Metadata fetches automatically in background',
                    'Clear cache if metadata seems stale',
                  ],
                ),
                const SizedBox(height: 12),
                _TroubleshootItem(
                  issue: 'Playlists load slowly',
                  solutions: [
                    'Videos stream one-by-one while you watch',
                    'Longer playlists take more time to populate',
                    'You can start playing while the sidebar loads',
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // Cache Control
          _CacheControlWidget(),
        ],
      ),
    );
  }
}

class _ExpandableTile extends StatelessWidget {
  const _ExpandableTile({
    required this.title,
    required this.icon,
    required this.isExpanded,
    required this.onTap,
    required this.child,
  });

  final String title;
  final IconData icon;
  final bool isExpanded;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      children: [
        InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 0),
            child: Row(
              children: [
                Icon(icon, size: 20, color: kPrimaryColor),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(
                  isExpanded
                      ? Icons.expand_less_outlined
                      : Icons.expand_more_outlined,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
        if (isExpanded) ...[
          const Divider(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 0),
            child: child,
          ),
        ],
      ],
    );
  }
}

class _ShortcutRow extends StatelessWidget {
  const _ShortcutRow({
    required this.keys,
    required this.action,
  });

  final String keys;
  final String action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              keys,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w600,
                fontFamily: 'monospace',
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              action,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _TroubleshootItem extends StatelessWidget {
  const _TroubleshootItem({
    required this.issue,
    required this.solutions,
  });

  final String issue;
  final List<String> solutions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '❌ $issue',
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w600,
            color: theme.colorScheme.error,
          ),
        ),
        const SizedBox(height: 6),
        ...solutions.map((solution) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 4, left: 16),
            child: Text(
              '• $solution',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          );
        }),
      ],
    );
  }
}

class _CacheControlWidget extends StatefulWidget {
  const _CacheControlWidget();

  @override
  State<_CacheControlWidget> createState() => _CacheControlWidgetState();
}

class _CacheControlWidgetState extends State<_CacheControlWidget> {
  late Map<String, int> _cacheStats;

  /// Keeps the counts live while the screen sits open — background resolves,
  /// playlist streaming and prewarming all grow the caches. getCacheStats() is
  /// two in-memory map-length reads, so a light poll is safe; it only repaints
  /// when a count actually changed.
  Timer? _statsTicker;

  @override
  void initState() {
    super.initState();
    _updateCacheStats();
    _statsTicker = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted) return;
      final fresh = YtDlpService.getCacheStats();
      final changed = fresh.entries
          .any((e) => _cacheStats[e.key] != e.value);
      if (changed) setState(() => _cacheStats = fresh);
    });
  }

  @override
  void dispose() {
    _statsTicker?.cancel();
    super.dispose();
  }

  void _updateCacheStats() {
    _cacheStats = YtDlpService.getCacheStats();
  }

  void _clearAllCaches() async {
    YtDlpService.clearCache();
    await YtDlpService.clearDatabaseCaches();
    _updateCacheStats();
    if (!mounted) return;
    setState(() {});
    showAppSnackBar(context, 'All caches cleared (DB + memory)');
  }

  void _clearResolveCache() async {
    YtDlpService.clearResolveCache();
    // Note: DB cache for URLs persists, user must clear via DB button
    _updateCacheStats();
    if (!mounted) return;
    setState(() {});
    showAppSnackBar(context, 'Memory cache cleared (URLs still cached in DB)');
  }

  void _clearDatabaseCache() async {
    await YtDlpService.clearDatabaseCaches();
    _updateCacheStats();
    if (!mounted) return;
    setState(() {});
    showAppSnackBar(context, 'Database cache cleared (persistent storage)');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.storage_outlined, size: 20, color: kPrimaryColor),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Cache & Performance',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Resolved URLs:',
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    '${_cacheStats['resolveCache']}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Cached Metadata:',
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    '${_cacheStats['metadataCache']}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Tip: Clear caches if videos resolve slowly or metadata seems stale.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontStyle: FontStyle.italic,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _clearResolveCache,
                icon: const Icon(Icons.delete_outline, size: 16),
                label: const Text('Memory'),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _clearDatabaseCache,
                icon: const Icon(Icons.storage_outlined, size: 16),
                label: const Text('Database'),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  backgroundColor: kPrimaryColor.withValues(alpha: 0.1),
                  foregroundColor: kPrimaryColor,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _clearAllCaches,
                icon: const Icon(Icons.delete_outline, size: 16),
                label: const Text('Clear All'),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  backgroundColor: theme.colorScheme.error.withValues(alpha: 0.1),
                  foregroundColor: theme.colorScheme.error,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _AboutSection extends StatelessWidget {
  const _AboutSection();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return _SettingsSection(
      title: 'About',
      icon: Icons.info_outline,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: kPrimaryColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.play_circle_filled,
                  color: kPrimaryColor,
                  size: 32,
                ),
              ),
              const SizedBox(width: 16),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'ViStream',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    'Application Name',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 20),
          _SettingsStatRow(label: 'Version', value: '1.0.0'),
          _SettingsStatRow(label: 'Build Number', value: '2026.06.16'),
          const SizedBox(height: 12),
          Text(
            'License Information',
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Licensed under the MIT License.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            icon: const Icon(Icons.description_outlined, size: 16),
            label: const Text('View Open Source Licenses'),
            onPressed: () => showLicensePage(
              context: context,
              applicationName: 'ViStream',
              applicationVersion: '1.0.0',
              applicationLegalese: '© 2026 ViStream. MIT License.',
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.title,
    required this.icon,
    required this.child,
  });

  final String title;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return DesktopCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: kPrimaryColor, size: 22),
              const SizedBox(width: 10),
              Text(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          child,
        ],
      ),
    );
  }
}

class _SettingsSwitch extends StatelessWidget {
  const _SettingsSwitch({
    required this.title,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      title: Text(title),
      value: value,
      onChanged: onChanged,
      activeThumbColor: kPrimaryColor,
      contentPadding: EdgeInsets.zero,
    );
  }
}

class _SettingsStatRow extends StatelessWidget {
  const _SettingsStatRow({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
