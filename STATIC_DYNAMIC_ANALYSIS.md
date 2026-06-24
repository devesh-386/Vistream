# ViStream App: Static vs Dynamic Analysis

## Summary
**Total Elements Analyzed:** 40+  
**Currently Static:** 18  
**Currently Dynamic:** 22  
**Improvement Opportunities:** 12 critical gaps

---

## Detailed Element-by-Element Breakdown

| Screen | Element | Current State | File:Line | Concern/Limitation | Suggestion for Improvement |
|--------|---------|---------------|-----------|-------------------|----------------------------|
| **Home** | Continue Watching cards | DYNAMIC | home_screen.dart:750-850 | Progress bar updates only on parent rebuild; doesn't track real-time playback | Stream `_player.position` to update bars every frame when video is active |
| **Home** | Metadata (title/thumbnail) | STATIC (async) | home_screen.dart:200-210 | URL metadata enriches in background but card doesn't auto-update; requires manual nav | Add `StreamBuilder` listening to yt-dlp completion; update card in-place |
| **Home** | Platform badges (Local/YouTube) | STATIC | home_screen.dart:440-460 | Hardcoded per-video; doesn't reflect actual source | Auto-detect from `video.filePath` and set dynamically on load |
| **Home** | Search results | DYNAMIC | home_screen.dart:300-400 | Client-side filter; no persistence across sessions | Cache search history; add recent searches dropdown |
| **Home** | Video count badge (3 Total Videos) | STATIC | home_screen.dart:310-320 | Updates only on Refresh or restart | Listen to library scan completion stream; update in real-time |
| **Recently Played** | Progress bars | DYNAMIC | recentlyplayed_screen.dart:380-400 | Now live-tracked during playback ✅ | Keep as-is (recently improved) |
| **Recently Played** | Progress percentage text | DYNAMIC | recentlyplayed_screen.dart:398-410 | Updates live when playing ✅ | Keep as-is |
| **Recently Played** | Last Played timestamp | STATIC | recentlyplayed_screen.dart:615-625 | Relative times ("3 min ago") freeze; never refresh after render | Add 60-second timer to recompute elapsed time; update display |
| **Recently Played** | Table sort (by name/date) | DYNAMIC | recentlyplayed_screen.dart:70-90 | Client-side only; resets on nav away | Persist sort preference to SharedPreferences; apply on load |
| **Recently Played** | Time filter buttons | DYNAMIC | recentlyplayed_screen.dart:220-240 | Client-side state; no DB-side filtering | Query with SQL `WHERE lastPlayed > ?` for efficiency; cache results |
| **Recently Played** | Video count in filter header | STATIC | recentlyplayed_screen.dart:230 | Shows total but not filtered count | Compute `filtered.length` and display next to filter label |
| **Player** | Playback position (current time) | DYNAMIC | player_screen.dart:1130-1145 | Streams from media_kit in real-time ✅ | Keep as-is; excellent |
| **Player** | Duration display | DYNAMIC | player_screen.dart:1120-1132 | Updated on load via stream ✅ | Keep as-is |
| **Player** | Progress seek bar | DYNAMIC | player_screen.dart:800-850 | Streams from `_player.position` and responds to taps ✅ | Keep as-is |
| **Player** | Volume slider state | DYNAMIC | player_screen.dart:1400-1450 | Per-session only; resets on Next/Previous | Store volume pref per device or globally; restore on playback start |
| **Player** | Playback speed state | STATIC (per-session) | player_screen.dart:700-750 | Set via control, but resets when switching to next video | Persist last-used speed; restore on any video start within session |
| **Player** | Aspect ratio state | STATIC (per-session) | player_screen.dart:650-700 | User sets it, resets on Next/Previous | Save to player state; restore on switch |
| **Player** | Brightness/zoom settings | STATIC (per-session) | player_screen.dart:500-600 | Per-video, but lost on nav or switch | Persist in `PlaybackSettings`; restore from DB |
| **Player** | Loading message ("Resolving URL…") | STATIC | player_screen.dart:900-950 | Generic text; no progress detail | Add progress spinner; show yt-dlp status (e.g., "Extracting stream... 50%") |
| **Player** | Error messages | STATIC | player_screen.dart:950-1000 | Technical messages (e.g., "HLS timeout"); confusing to users | Map error codes to user-friendly text (e.g., "Video not available in your region") |
| **Playlists** | Playlist list | DYNAMIC (manual) | playlists_screen.dart:100-200 | Loaded once; only refreshes on explicit create/import/delete | Listen to playlist DB stream; add new playlists to list in real-time |
| **Playlists** | Video count in playlist badge | STATIC | playlists_screen.dart:250-300 | Shows count at load time; doesn't update if videos added/removed | Compute count reactively from `playlist.videoIds.length`; wrap in `StreamBuilder` if querying DB |
| **Playlists** | Sidebar video queue | SEMI-DYNAMIC | playlists_screen.dart:500-600 | Loads on tap; pagination on scroll | Preload queue on scroll-near-bottom; add "load more" indicator |
| **Favorites** | Favorites list | STATIC (manual refresh) | favorites_screen.dart:100-200 | Loads once; doesn't reflect additions until Refresh tapped | Use `StreamBuilder` on `_store.favoritesStream()` (create if missing) |
| **Favorites** | Progress bars | MISSING | favorites_screen.dart:300-400 | No progress display; can't see resume position | Add progress bars like Continue Watching; calculate from DB |
| **Favorites** | Thumbnail images | DYNAMIC | favorites_screen.dart:250-350 | Loaded on demand; may show placeholder briefly | Pre-generate thumbnails during scan; cache aggressively |
| **Watch Later** | Watch Later list | STATIC (manual refresh) | watchlater_screen.dart:100-200 | Doesn't auto-update when videos added | Use `StreamBuilder` on favorites/watch-later DB stream |
| **Watch Later** | "Added date" label | MISSING | watchlater_screen.dart:300 | Videos show no context for why they were saved | Add `dateAdded` field to VideoItem; display as "Saved 2 days ago" |
| **Watch Later** | Progress bars | MISSING | watchlater_screen.dart:300-400 | No progress; users can't see if partially watched | Add progress bars from resume position; match Continue Watching UX |
| **Settings** | Theme toggle | DYNAMIC | settings_screen.dart:100-150 | Changes theme in real-time ✅ | Keep as-is |
| **Settings** | Playback defaults (speed, volume) | DYNAMIC | settings_screen.dart:200-300 | Updates `_playbackSettings` and saves ✅ | Keep as-is; verify restoration on app restart |
| **Settings** | Storage stats | STATIC | settings_screen.dart:400-500 | Shows cache size at load; doesn't update as cache grows/shrinks | Recompute on user focus (using `WidgetsBindingObserver`); show real-time stat |
| **PiP** | Window size/position | DYNAMIC | main.dart:800-900 | Tracks via `_savedWindowBounds` ✅ | Keep as-is |
| **PiP** | PiP active state | DYNAMIC | main.dart:250-300 | Synced with `_pipActive` bool ✅ | Keep as-is |
| **PiP** | Float/dock toggle | STATIC | main.dart:750-800 | Manual button; no persistence | Save PiP mode (float/dock) to prefs; restore on app restart |
| **Global** | Recently played list | SEMI-DYNAMIC | library_store.dart:200-300 | Refreshed on app focus but not in real-time | Add watcher on DB changes; update list without full reload |
| **Global** | Continue watching shelf | SEMI-DYNAMIC | main.dart:580-620 | Refreshed after playback stops; doesn't update mid-session | Update on `onProgress` callback for instant feedback |
| **Global** | Relative timestamps everywhere | STATIC | multiple files | "5 min ago" freezes after render | Centralize in a `RelativeTimeWidget` with 60s refresh timer |

---

## Critical Gaps & Opportunities

### 🔴 High Priority (User-visible issues)
1. **Frozen timestamps** — "5 min ago" never updates; becomes inaccurate
2. **Missing progress on Favorites/Watch Later** — Users can't see resume position
3. **Manual refresh required** — Playlist/Favorites changes don't auto-reflect
4. **Lost playback state** — Speed/aspect/zoom reset on Next/Previous
5. **No stream persistence** — List refreshes don't preserve scroll position

### 🟡 Medium Priority (UX improvements)
6. **Generic error messages** — "HLS timeout" confuses users
7. **No real-time metadata** — URL enrichment doesn't update cards in-place
8. **Slow playlist loading** — No pagination or preload hints
9. **Hidden playback context** — Watch Later has no "added date"
10. **Basic loading states** — No progress indication during yt-dlp resolve

### 🟢 Low Priority (Polish)
11. **PiP mode not persisted** — Float/dock preference resets
12. **Storage stats stale** — Cache size doesn't update live

---

## Recommended Refactor Roadmap

### Phase 1: Quick Wins (1-2 hours)
- [ ] Add relative timestamp refresh timer (60s loop)
- [ ] Add progress bars to Favorites/Watch Later screens
- [ ] Add "Added date" label to Watch Later items
- [ ] Persist PiP mode preference

### Phase 2: Stream Architecture (4-6 hours)
- [ ] Create `favoritesStream()` in LibraryStore
- [ ] Create `watchLaterStream()` in LibraryStore
- [ ] Create `playlistsStream()` in LibraryStore
- [ ] Wire `StreamBuilder` on Favorites/Watch Later/Playlists screens
- [ ] Move list updates from manual refresh to reactive streams

### Phase 3: Playback State (3-4 hours)
- [ ] Persist `playbackSpeed` per device/session in SharedPreferences
- [ ] Persist `aspectRatio`, `zoom`, `brightness` in `PlaybackSettings`
- [ ] Restore on video start
- [ ] Handle reset when user explicitly changes setting

### Phase 4: UX Polish (2-3 hours)
- [ ] Map error codes to user-friendly messages
- [ ] Improve loading states (show yt-dlp progress)
- [ ] Add pagination hints in Playlists sidebar
- [ ] Preload next playlist page on scroll

---

## Implementation Notes

### For Timestamps:
```dart
// Create a StatefulWidget that rebuilds every 60s
class RelativeTimeWidget extends StatefulWidget {
  final DateTime time;
  @override
  State<RelativeTimeWidget> createState() => _RelativeTimeWidgetState();
}

class _RelativeTimeWidgetState extends State<RelativeTimeWidget> {
  @override
  void initState() {
    super.initState();
    Timer.periodic(Duration(seconds: 60), (_) {
      if (mounted) setState(() {});
    });
  }
  // ...
}
```

### For DB Streams:
```dart
// In LibraryStore
Stream<List<VideoItem>> favoritesStream() {
  return _db.watch(...).map((rows) => rows.map(VideoItem.from).toList());
}

// In FavoritesScreen
StreamBuilder<List<VideoItem>>(
  stream: widget.store.favoritesStream(),
  builder: (context, snapshot) {
    if (snapshot.hasData) return FavoritesList(snapshot.data);
    return LoadingPlaceholder();
  },
)
```

---

## Files to Update (Priority Order)
1. `recentlyplayed_screen.dart` — Add timestamp refresh + sort persistence
2. `favorites_screen.dart` — Add progress bars + StreamBuilder
3. `watchlater_screen.dart` — Add progress bars + date label + StreamBuilder
4. `library_store.dart` — Add favoritesStream(), watchLaterStream(), playlistsStream()
5. `playlists_screen.dart` — Wire to playlistsStream()
6. `player_screen.dart` — Persist speed/aspect/zoom
7. `settings_screen.dart` — Add relative time refresh widget
