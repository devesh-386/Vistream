# Video Player Desktop — Project Context

Use this as Claude Project knowledge. It summarizes the app, the SQLite backend
that was added, and the current state so any new chat starts fully informed.

## The app
A Flutter **desktop** video player (Windows) for a single user. It:
- Scans local drives ("This PC") and plays local video files.
- Streams online videos from any URL (YouTube, Instagram, Facebook, Vimeo,
  Dailymotion, MP4, HLS) inside the app.
- Frontend features: Home, Favorites, Recently Played, Watch Later, Continue
  Watching, Settings, a custom Player, and Picture-in-Picture.
- Stack: Flutter/Dart, media_kit (mpv) for playback, yt-dlp for URL resolving.

## Locations
- Canonical project: `C:\Vplayer (2)\Vplayer` (note the space in the name).
  This is the GitHub-repo base `coptercode/videoplayer-application-jun26`
  (private/unreachable online) copied locally.
- Ignore `C:\curser\curser` — an older divergent copy with a wrong backend.
- Flutter SDK on the machine: `C:\curser\curser\flutter\bin` (add to PATH).
- Native Windows build requires Visual Studio 2022 + "Desktop development
  with C++".

## What was added — SQLite backend (single user, no server)
DB file `private_cloud_theater.db`, schema **v2**, via `sqflite_common_ffi`.

Files:
- `lib/services/database_service.dart` — singleton, FFI init, schema +
  v1→v2 migration; `init()` takes an optional `pathOverride` (tests use
  `inMemoryDatabasePath`).
- `lib/models/db_models.dart` — `VideoRow` + history / continue-watching rows.
- `lib/repositories/app_repositories.dart` — `VideoRepository`
  (`upsertBySourceKey`), `FavoriteRepository`, `WatchLaterRepository`,
  `HistoryRepository`, `ContinueWatchingRepository`.
- `lib/repositories/library_store.dart` — facade the UI calls (no SQL in UI).
- Wired into `lib/main.dart` (loads/saves all lists, saves throttled playback
  progress, resolves resume position) and `lib/screens/player_screen.dart`
  (reports progress, seeks to resume). `home_screen.dart` already renders the
  Continue Watching shelf.
- `pubspec.yaml` gained `sqflite_common_ffi` and `path`.
- Tests: `test/backend_test.dart` (8 tests), updated `test/widget_test.dart`.

### Schema (tables)
`videos` (id, **source_key UNIQUE**, video_type LOCAL/NETWORK, source_platform,
title, file_path, source_url, thumbnail_path, duration_seconds, resolution,
file_size, format, created_at), `playback_history`, `favorites`, `watch_later`,
`continue_watching` (position/duration/progress%), `settings`.

### Key design decision
Every video is keyed by **`source_key`** = file path for local videos, URL for
network videos. This fixes the original bug where favoriting/recording a
YouTube/Instagram/Facebook URL silently failed (URLs have no file path). All
four features — Favorites, Watch Later, Recently Played (with a Network filter),
and Continue Watching — work for BOTH local and network videos, and persist
across restarts.

## Status
- `flutter pub get`, `flutter test` (8/8 pass), `dart analyze` (0 errors,
  only pre-existing info-level deprecation lints) all green.
- Native `flutter run -d windows` **not yet visually confirmed**. The earlier
  failure was only a stale CMake cache (folder copied from old `c:\Vplayer`
  path); fixed with `flutter clean`.

## Next steps for any new chat
See `HANDOFF.md` in the project root for the exact verify-and-run checklist:
`flutter pub get` → `flutter analyze lib test` → `flutter test` →
`flutter run -d windows` → manually verify favorites/watch-later/resume persist
across a restart and the Network history filter works. Do not rebuild or
redesign the backend; only fix what's broken.
```
