# Continuation task — verify & run an already-built SQLite backend

You are taking over a Flutter desktop video player. The SQLite backend is
ALREADY BUILT, WIRED, AND UNIT-TESTED in this project. DO NOT rebuild it from
scratch and DO NOT redesign the schema. Your job is to verify it compiles,
runs, and works end-to-end on this machine — then fix only what's broken.

## Project
- Root: C:\Vplayer (2)\Vplayer   (note the space in the folder name)
- Flutter desktop app (Windows). A Flutter SDK exists at:
  C:\curser\curser\flutter\bin   (add to PATH if `flutter` isn't found)
- Native Windows build needs Visual Studio 2022 with the
  "Desktop development with C++" workload.

## What was built (do not regenerate)
A video-centric SQLite layer (DB file: private_cloud_theater.db, schema v2):
- lib/services/database_service.dart — singleton, FFI (sqflite_common_ffi),
  schema + v1→v2 migration. init() accepts an optional pathOverride for tests.
- lib/models/db_models.dart — VideoRow + history/continue-watching rows.
- lib/repositories/app_repositories.dart — VideoRepository (upsertBySourceKey),
  FavoriteRepository, WatchLaterRepository, HistoryRepository,
  ContinueWatchingRepository.
- lib/repositories/library_store.dart — the facade the UI calls.
- Wired into lib/main.dart (loads/saves all lists, saves playback progress,
  resolves resume position) and lib/screens/player_screen.dart
  (reports progress, seeks to resume). home_screen.dart already renders the
  Continue Watching shelf.
- pubspec.yaml has sqflite_common_ffi and path added.
- Tests: test/backend_test.dart (8 tests) and an updated test/widget_test.dart.

## Key design point (keep it)
Every video is keyed by `source_key`: the FILE PATH for local videos and the
URL for network videos. This is the fix for the original bug where favoriting/
recording a YouTube/Instagram/Facebook URL silently failed (URLs have no file
path). Favorites, Watch Later, Recently Played (with a Network filter) and
Continue Watching all work for BOTH local and network videos.

## What is NOT yet confirmed
The app has NOT been launched on Windows yet. A previous run failed only due to
a stale CMake cache (this folder was copied from an old c:\Vplayer path);
`flutter clean` already fixed that.

## Do this now
1. `flutter pub get`
2. `flutter analyze lib test`   → expect 0 errors (pre-existing info-level
   deprecation lints in base screens are fine, ignore them).
3. `flutter test`               → expect all tests to pass.
4. `flutter run -d windows`     → app should launch.
5. Manually verify, then report results:
   - Favorite a local video AND paste a YouTube URL and favorite it →
     restart the app → both still in Favorites.
   - Add something to Watch Later → restart → still there.
   - Play a video ~30s in, leave the player → Home "Continue Watching" shelf
     shows it → reopen → it resumes near where you left off.
   - Home → Network filter shows only URL-sourced history.

If a step fails, fix the minimal cause and re-verify. Report what passed/failed
with the actual command output. Do not refactor working code.
