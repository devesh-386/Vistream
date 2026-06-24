#ifndef RUNNER_JUMP_LIST_H_
#define RUNNER_JUMP_LIST_H_

// Sets the explicit AppUserModelID for this process so Windows treats the app
// as a single, jump-list-capable identity. Call once, very early in startup
// (before any window is created), on the same thread that owns the UI.
void SetAppUserModelId();

// Registers the ViStream taskbar jump list (ViStream, Favorites, Playlists,
// Watch Later) via the ICustomDestinationList COM API. Each task relaunches the
// current executable with a --jump-list=<page> argument. Safe to call once at
// startup; silently no-ops on failure.
void RegisterJumpList();

#endif  // RUNNER_JUMP_LIST_H_
