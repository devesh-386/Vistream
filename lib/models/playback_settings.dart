import 'package:vistream/screens/screen_shared.dart' show AppThemeMode;

class PlaybackSettings {
  PlaybackSettings({
    this.autoResume = true,
    this.rememberVolume = true,
    this.rememberBrightness = false,
    this.defaultSpeed = 1.0,
    this.keyboardShortcuts = true,
    this.showShortcutHints = true,
    this.shortcutsIntroSeen = false,
    this.hardwareAcceleration = true,
    this.volume = 75.0,
    this.brightness = 0.8,
    this.themeMode = AppThemeMode.system,
    this.pipOffsetX,
    this.pipOffsetY,
    this.openSubtitlesApiKey,
  });

  bool autoResume;
  bool rememberVolume;
  bool rememberBrightness;
  double defaultSpeed;
  bool keyboardShortcuts;

  /// When true ("learning hover"), player control tooltips append their keyboard
  /// shortcut, e.g. "Play (Space)". When false, tooltips show the action only.
  bool showShortcutHints;

  /// Set once the first-run keyboard-shortcuts overlay has been shown, so it only
  /// appears the first time the player is opened on a new device.
  bool shortcutsIntroSeen;
  bool hardwareAcceleration;
  double volume;
  double brightness;
  AppThemeMode themeMode;

  /// Last dragged position of the in-app floating PiP window. Null means the
  /// user never moved it, so it keeps the default bottom-right dock position.
  double? pipOffsetX;
  double? pipOffsetY;

  /// User's free OpenSubtitles.com API key, pasted in Settings. Null/empty
  /// falls back to the legacy no-key rest.opensubtitles.org endpoint.
  String? openSubtitlesApiKey;

  factory PlaybackSettings.fromJson(Map<String, dynamic> json) {
    AppThemeMode parseTheme(String? val) {
      if (val == null) return AppThemeMode.system;
      return AppThemeMode.values.firstWhere(
        (e) => e.toString() == val,
        orElse: () => AppThemeMode.system,
      );
    }

    return PlaybackSettings(
      autoResume: json['autoResume'] ?? true,
      rememberVolume: json['rememberVolume'] ?? true,
      rememberBrightness: json['rememberBrightness'] ?? false,
      defaultSpeed: (json['defaultSpeed'] as num?)?.toDouble() ?? 1.0,
      keyboardShortcuts: json['keyboardShortcuts'] ?? true,
      showShortcutHints: json['showShortcutHints'] ?? true,
      shortcutsIntroSeen: json['shortcutsIntroSeen'] ?? false,
      hardwareAcceleration: json['hardwareAcceleration'] ?? true,
      volume: (json['volume'] as num?)?.toDouble() ?? 75.0,
      brightness: (json['brightness'] as num?)?.toDouble() ?? 0.8,
      themeMode: parseTheme(json['themeMode']),
      pipOffsetX: (json['pipOffsetX'] as num?)?.toDouble(),
      pipOffsetY: (json['pipOffsetY'] as num?)?.toDouble(),
      openSubtitlesApiKey: json['openSubtitlesApiKey'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'autoResume': autoResume,
      'rememberVolume': rememberVolume,
      'rememberBrightness': rememberBrightness,
      'defaultSpeed': defaultSpeed,
      'keyboardShortcuts': keyboardShortcuts,
      'showShortcutHints': showShortcutHints,
      'shortcutsIntroSeen': shortcutsIntroSeen,
      'hardwareAcceleration': hardwareAcceleration,
      'volume': volume,
      'brightness': brightness,
      'themeMode': themeMode.toString(),
      'pipOffsetX': pipOffsetX,
      'pipOffsetY': pipOffsetY,
      'openSubtitlesApiKey': openSubtitlesApiKey,
    };
  }

  PlaybackSettings copyWith({
    bool? autoResume,
    bool? rememberVolume,
    bool? rememberBrightness,
    double? defaultSpeed,
    bool? keyboardShortcuts,
    bool? showShortcutHints,
    bool? shortcutsIntroSeen,
    bool? hardwareAcceleration,
    double? volume,
    double? brightness,
    AppThemeMode? themeMode,
    double? pipOffsetX,
    double? pipOffsetY,
    String? openSubtitlesApiKey,
  }) {
    return PlaybackSettings(
      autoResume: autoResume ?? this.autoResume,
      rememberVolume: rememberVolume ?? this.rememberVolume,
      rememberBrightness: rememberBrightness ?? this.rememberBrightness,
      defaultSpeed: defaultSpeed ?? this.defaultSpeed,
      keyboardShortcuts: keyboardShortcuts ?? this.keyboardShortcuts,
      showShortcutHints: showShortcutHints ?? this.showShortcutHints,
      shortcutsIntroSeen: shortcutsIntroSeen ?? this.shortcutsIntroSeen,
      hardwareAcceleration: hardwareAcceleration ?? this.hardwareAcceleration,
      volume: volume ?? this.volume,
      brightness: brightness ?? this.brightness,
      themeMode: themeMode ?? this.themeMode,
      pipOffsetX: pipOffsetX ?? this.pipOffsetX,
      pipOffsetY: pipOffsetY ?? this.pipOffsetY,
      openSubtitlesApiKey: openSubtitlesApiKey ?? this.openSubtitlesApiKey,
    );
  }
}
