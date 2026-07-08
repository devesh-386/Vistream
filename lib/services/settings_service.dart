import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

import '../models/playback_settings.dart';
import 'dpapi_windows.dart';

class SettingsService {
  static final SettingsService _instance = SettingsService._internal();

  factory SettingsService() {
    return _instance;
  }

  SettingsService._internal();

  PlaybackSettings _settings = PlaybackSettings();

  /// Key under which the DPAPI-encrypted API key is stored in settings.json.
  /// Kept separate from the plaintext `openSubtitlesApiKey` field so the
  /// in-memory model can keep a simple `String?` while the on-disk form is
  /// always ciphertext (or absent).
  static const _encryptedApiKeyField = 'openSubtitlesApiKeyEnc';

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

        final encrypted = json[_encryptedApiKeyField] as String?;
        if (encrypted != null && encrypted.isNotEmpty) {
          _settings.openSubtitlesApiKey = DpapiWindows.unprotect(encrypted);
        } else if (_settings.openSubtitlesApiKey != null &&
            _settings.openSubtitlesApiKey!.isNotEmpty) {
          // One-time migration: an older build stored the key in plaintext
          // under `openSubtitlesApiKey` directly. Re-save so it gets
          // encrypted and the plaintext copy is stripped from disk.
          await _writeSettingsFile(_settings);
        } else {
          _settings.openSubtitlesApiKey = null;
        }
      }
    } catch (_) {
      // Return defaults if parsing fails
    }
    return _settings;
  }

  Future<void> saveSettings(PlaybackSettings settings) async {
    _settings = settings;
    await _writeSettingsFile(settings);
  }

  /// Writes settings.json with the API key DPAPI-encrypted (tied to the
  /// current Windows user account) under [_encryptedApiKeyField]. The
  /// plaintext `openSubtitlesApiKey` field is always stripped before the
  /// JSON hits disk — it only ever exists in memory.
  Future<void> _writeSettingsFile(PlaybackSettings settings) async {
    try {
      final file = await _settingsFile;
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      final json = settings.toJson();
      json['openSubtitlesApiKey'] = null;
      final apiKey = settings.openSubtitlesApiKey;
      json[_encryptedApiKeyField] =
          (apiKey == null || apiKey.isEmpty) ? null : DpapiWindows.protect(apiKey);
      await file.writeAsString(jsonEncode(json));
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
