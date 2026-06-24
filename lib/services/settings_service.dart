import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

import '../models/playback_settings.dart';

class SettingsService {
  static final SettingsService _instance = SettingsService._internal();

  factory SettingsService() {
    return _instance;
  }

  SettingsService._internal();

  PlaybackSettings _settings = PlaybackSettings();

  PlaybackSettings get settings => _settings;

  Future<File> get _settingsFile async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/settings.json');
  }

  Future<PlaybackSettings> loadSettings() async {
    try {
      final file = await _settingsFile;
      if (file.existsSync()) {
        final content = await file.readAsString();
        final json = jsonDecode(content) as Map<String, dynamic>;
        _settings = PlaybackSettings.fromJson(json);
      }
    } catch (_) {
      // Return defaults if parsing fails
    }
    return _settings;
  }

  Future<void> saveSettings(PlaybackSettings settings) async {
    _settings = settings;
    try {
      final file = await _settingsFile;
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      await file.writeAsString(jsonEncode(_settings.toJson()));
    } catch (_) {
      // Ignore write errors
    }
  }

  /// Update specific setting without reloading from disk.
  Future<void> updateSetting<T>(T Function(PlaybackSettings) update) async {
    final updated = update(_settings);
    if (updated is PlaybackSettings) {
      await saveSettings(updated);
    }
  }
}
