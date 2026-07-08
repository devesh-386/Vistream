import 'package:flutter_test/flutter_test.dart';

import 'package:vistream/models/playback_settings.dart';
import 'package:vistream/screens/screen_shared.dart' show AppThemeMode;

void main() {
  test('toJson/fromJson round-trips every field, including the API key', () {
    final original = PlaybackSettings(
      autoResume: false,
      rememberVolume: false,
      rememberBrightness: true,
      keyboardShortcuts: false,
      showShortcutHints: false,
      shortcutsIntroSeen: true,
      hardwareAcceleration: false,
      volume: 42.0,
      brightness: 0.3,
      themeMode: AppThemeMode.dark,
      pipOffsetX: 12.5,
      pipOffsetY: 34.5,
      openSubtitlesApiKey: 'abc123',
    );

    final restored = PlaybackSettings.fromJson(original.toJson());

    expect(restored.autoResume, original.autoResume);
    expect(restored.rememberVolume, original.rememberVolume);
    expect(restored.rememberBrightness, original.rememberBrightness);
    expect(restored.keyboardShortcuts, original.keyboardShortcuts);
    expect(restored.showShortcutHints, original.showShortcutHints);
    expect(restored.shortcutsIntroSeen, original.shortcutsIntroSeen);
    expect(restored.hardwareAcceleration, original.hardwareAcceleration);
    expect(restored.volume, original.volume);
    expect(restored.brightness, original.brightness);
    expect(restored.themeMode, original.themeMode);
    expect(restored.pipOffsetX, original.pipOffsetX);
    expect(restored.pipOffsetY, original.pipOffsetY);
    expect(restored.openSubtitlesApiKey, 'abc123');
  });

  test('fromJson defaults gracefully on an empty map', () {
    final s = PlaybackSettings.fromJson({});
    expect(s.autoResume, isTrue);
    expect(s.themeMode, AppThemeMode.system);
    expect(s.openSubtitlesApiKey, isNull);
  });

  test('copyWith only overrides the given fields', () {
    final base = PlaybackSettings(volume: 50.0, openSubtitlesApiKey: 'old-key');
    final updated = base.copyWith(openSubtitlesApiKey: 'new-key');

    expect(updated.openSubtitlesApiKey, 'new-key');
    expect(updated.volume, 50.0); // untouched field preserved
  });
}
