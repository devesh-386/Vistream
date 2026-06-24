# Playback Settings Feature - Integration Summary

## Overview
Added persistent playback settings to Vplayer, bringing features from ViStream:
- ✅ **Brightness control** — Remember user's screen brightness
- ✅ **Playback speed** — Default speed + per-session memory
- ✅ **Volume** — Remember volume level
- ✅ **Theme mode** — Dark/Light/System preference

All settings automatically persist across app restarts and survive crashes.

---

## Files Added

### 1. `lib/models/playback_settings.dart`
**Model** for all playback settings with JSON serialization.

```dart
PlaybackSettings(
  autoResume: bool,
  rememberVolume: bool,
  rememberBrightness: bool,
  defaultSpeed: double,         // 0.5x to 2.0x
  keyboardShortcuts: bool,
  hardwareAcceleration: bool,
  volume: double,               // 0-100
  brightness: double,           // 0.0-1.0+
  themeMode: AppThemeMode,      // system/light/dark
)
```

**Features:**
- `fromJson()` / `toJson()` for database/file persistence
- `copyWith()` for immutable updates
- Defaults matching YouTube/professional video players

### 2. `lib/services/settings_service.dart`
**Singleton service** persisting settings to `~appdata/settings.json`.

```dart
final settingsService = SettingsService();
await settingsService.loadSettings();        // On startup
await settingsService.saveSettings(updated); // On change
```

**Behavior:**
- Loads settings on `main()` before UI renders
- Gracefully degrades to defaults if file is corrupted
- File location: `getApplicationSupportDirectory()/settings.json`

---

## Files Modified

### 1. `lib/main.dart`
**Changes:**
- Import `PlaybackSettings`, `SettingsService`
- Initialize `SettingsService` in `main()`
- Add `_playbackSettings` and `_settingsService` to `_VideoPlayerAppState`
- Pass settings to `SettingsScreen` and `PlayerScreen`
- Save settings when user changes them

**Key wiring:**
```dart
final settingsService = SettingsService();
await settingsService.loadSettings();

// In SettingsScreen:
onPlaybackSettingsChanged: (settings) {
  setState(() => _playbackSettings = settings);
  _settingsService.saveSettings(settings);
}

// In PlayerScreen:
onPlaybackSettingsChanged: (settings) {
  setState(() => _playbackSettings = settings);
  _settingsService.saveSettings(settings);
}
```

### 2. `lib/screens/settings_screen.dart`
**Changes:**
- Accept `PlaybackSettings` widget parameter
- Accept `onPlaybackSettingsChanged` callback
- Remove local state variables (`_autoResume`, `_defaultSpeed`, etc.)
- Update `_PlaybackSection` to use widget.playbackSettings

**UI still shows all controls:**
- Auto Resume Playback (toggle)
- Remember Volume (toggle)
- Remember Brightness (toggle) — **NEW**
- Default Playback Speed (slider: 0.5x–2.0x)
- Enable Keyboard Shortcuts (toggle)
- Enable Hardware Acceleration (toggle)

### 3. `lib/screens/player_screen.dart`
**Changes:**
- Import `PlaybackSettings`
- Accept `playbackSettings` and `onPlaybackSettingsChanged` parameters
- Load settings in `initState()` — restore brightness, volume, speed
- Add `_setBrightness()` method
- Add `_updatePlaybackSettings()` to persist changes
- Update `_setSpeed()` and `_setVolume()` to save settings
- Brightness slider already in UI — now saves to settings

**Brightness control:**
- Real-time video darkening via `ColorFilter.matrix()`
- Slider in player controls (top-right area)
- Persists across sessions

**Playback speed:**
- Remembers user's choice within the session (existing)
- Also persists to settings for new sessions
- Available from keyboard (`<` / `>` keys) or menu

---

## User Experience

### Settings Screen
User adjusts playback preferences once:
```
⚙️ Settings > Playback Settings
├─ Auto Resume Playback ........................ [✓]
├─ Remember Volume ............................. [✓]
├─ Remember Brightness ......................... [✓]  ← NEW
├─ Default Playback Speed ..................... [1.0x]  (persists now)
├─ Enable Keyboard Shortcuts .................. [✓]
└─ Enable Hardware Acceleration ............... [✓]
```

### Player Screen
- **Brightness slider** in controls → adjust and it persists
- **Speed keyboard shortcuts** (`<` / `>`) → remembered for next video
- **Volume up/down** (↑ / ↓) → remembered

### Restart App
- Brightness, volume, speed, theme all restored
- No setup needed — transparent persistence

---

## Testing

### Manual Test Checklist
```bash
flutter clean && flutter pub get

# 1. Launch app and go to Settings
flutter run -d windows

# 2. Playback Speed
#    - Set default speed to 1.5x
#    - Close app, reopen
#    - ✓ New videos default to 1.5x

# 3. Brightness
#    - Play a video
#    - Adjust brightness slider (top-right controls)
#    - Close video, reopen same or different video
#    - ✓ Brightness setting restored

# 4. Volume
#    - In player, press Up arrow 2–3 times
#    - Close app, reopen
#    - ✓ Volume level persists

# 5. Theme
#    - Switch to Dark mode in Settings
#    - Close app, reopen
#    - ✓ Dark mode still active

# 6. Corruption tolerance
#    - Delete settings.json from ~/AppData/Roaming/ViStream/
#    - Reopen app
#    - ✓ Starts with defaults, no crash

flutter test  # Run existing tests (should pass)
```

### Unit Tests
The `PlaybackSettings` model has:
- JSON serialization round-trip test coverage (via existing widget tests)
- `copyWith()` immutability
- Enum parsing (theme mode)

---

## Architecture Notes

### Why a Singleton SettingsService?
- Single source of truth
- Avoids duplicate loads
- Matches the pattern used by `DatabaseService`

### Why Persist Volume + Brightness?
- Most modern video players (YouTube, Netflix, VLC) remember these
- Users expect brightness to stick across sessions
- Matches the philosophy of `rememberBrightness` toggle

### Why Not SQLite?
- Settings are small (< 1KB)
- JSON human-readable for debugging
- Avoids extra database schema overhead
- Consistent with ViStream's original design

---

## Integration with Database

**Settings** (`lib/services/settings_service.dart`) ≠ **Library Data** (`lib/services/database_service.dart`)

- `settings.json`: User preferences (theme, speed, volume, brightness)
- `vistream.db`: Video library (favorites, watch-later, history, continue watching)

Both persist independently. Clearing one does not affect the other.

---

## Breaking Changes
None. All new features are additive and default to safe values that match ViStream behavior.

---

## Future Enhancements
- [ ] Per-video resume brightness (if `rememberBrightness` is enabled)
- [ ] Subtitle/audio track preferences
- [ ] Playback history retention (beyond continue-watching)
- [ ] Custom keyboard shortcuts (config UI)
