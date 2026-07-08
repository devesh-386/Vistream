import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'settings_service.dart';

/// Thrown by [OpenSubtitlesService.download] with a human-readable reason so
/// the UI can show *why* a download failed instead of a generic message.
class SubtitleDownloadException implements Exception {
  SubtitleDownloadException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A single subtitle search result from OpenSubtitles.
class SubtitleResult {
  const SubtitleResult({
    required this.fileId,
    required this.fileName,
    required this.language,
    required this.langCode,
    required this.downloads,
    this.legacyZipUrl,
  });

  final String fileId;
  final String fileName;
  final String language;
  final String langCode;
  final int downloads;

  /// Only set when using the legacy no-key fallback, which returns a direct
  /// zip link instead of a downloadable file id.
  final String? legacyZipUrl;
}

/// Client for OpenSubtitles subtitle search/download, with a fallback to the
/// legacy REST mirror when no API key is configured. The key is set by the
/// user in Settings → Subtitles (see `_SubtitlesSection` in
/// `settings_screen.dart`) and read live from [SettingsService].
///
/// Downloaded subtitles are cached permanently under the app-support
/// directory (`subtitles/`), keyed by OpenSubtitles file id, so the same
/// subtitle is never downloaded twice.
class OpenSubtitlesService {
  OpenSubtitlesService._();
  static final instance = OpenSubtitlesService._();

  static const _userAgent = 'ViStream v1.0';
  static const _apiBase = 'https://api.opensubtitles.com/api/v1';

  /// Key pasted into Settings → Subtitles. Read live (not cached) so a key
  /// saved mid-session takes effect on the very next search/download.
  String get _apiKey => SettingsService().settings.openSubtitlesApiKey ?? '';

  bool get hasApiKey => _apiKey.isNotEmpty;

  Future<Directory> _subtitleDir() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'subtitles'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Searches by free-text title. Results are sorted by download count
  /// (proxy for match quality) same as VLSub.
  Future<List<SubtitleResult>> search(String query, {String? langCode}) {
    return hasApiKey ? _searchApiKey(query, langCode) : _searchLegacy(query, langCode);
  }

  Future<List<SubtitleResult>> _searchApiKey(String query, String? langCode) async {
    final params = {
      'query': query,
      if (langCode != null && langCode != 'all') 'languages': langCode,
    };
    final uri = Uri.parse('$_apiBase/subtitles').replace(queryParameters: params);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(uri);
      req.headers.set('Api-Key', _apiKey);
      req.headers.set('User-Agent', _userAgent);
      req.headers.set('Accept', 'application/json');
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return [];
      final body = await res.transform(const Utf8Decoder(allowMalformed: true)).join();
      final data = jsonDecode(body);
      final items = (data['data'] as List? ?? [])
          .cast<Map<String, dynamic>>()
          .map((row) {
            final attrs = row['attributes'] as Map<String, dynamic>? ?? {};
            final files = attrs['files'] as List? ?? [];
            if (files.isEmpty) return null;
            final file = files.first as Map<String, dynamic>;
            return SubtitleResult(
              fileId: '${file['file_id']}',
              fileName: file['file_name'] as String? ?? attrs['release'] as String? ?? 'subtitle',
              language: attrs['language'] as String? ?? '',
              langCode: attrs['language'] as String? ?? '',
              downloads: (attrs['download_count'] as num?)?.toInt() ?? 0,
            );
          })
          .whereType<SubtitleResult>()
          .toList()
        ..sort((a, b) => b.downloads.compareTo(a.downloads));
      return items.take(100).toList();
    } finally {
      client.close();
    }
  }

  /// Legacy no-key fallback via rest.opensubtitles.org. Kept so the feature
  /// still works before an API key is configured.
  Future<List<SubtitleResult>> _searchLegacy(String query, String? langCode) async {
    final encoded = Uri.encodeComponent(query);
    final lang = (langCode == null || langCode == 'all') ? 'all' : langCode;
    final uri = Uri.parse(
        'https://rest.opensubtitles.org/search/query-$encoded/sublanguageid-$lang');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(uri);
      req.headers.set('X-User-Agent', 'TemporaryUserAgent');
      req.headers.set('Accept', 'application/json');
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return [];
      final body = await res.transform(const Utf8Decoder(allowMalformed: true)).join();
      final data = jsonDecode(body);
      if (data is! List) return [];
      final items = data
          .cast<Map<String, dynamic>>()
          .map((m) => SubtitleResult(
                fileId: m['IDSubtitleFile'] as String? ?? '',
                fileName: m['SubFileName'] as String? ?? '',
                language: m['LanguageName'] as String? ?? '',
                langCode: m['SubLanguageID'] as String? ?? '',
                downloads: int.tryParse(m['SubDownloadsCnt'] as String? ?? '0') ?? 0,
                legacyZipUrl: m['ZipDownloadLink'] as String?,
              ))
          .where((r) => r.fileId.isNotEmpty)
          .toList()
        ..sort((a, b) => b.downloads.compareTo(a.downloads));
      return items.take(100).toList();
    } finally {
      client.close();
    }
  }

  /// Returns the local path for [sub], downloading and permanently caching it
  /// first if not already on disk. Safe to call repeatedly for the same
  /// result — subsequent calls are a cache hit with no network request.
  Future<String?> download(SubtitleResult sub) async {
    final dir = await _subtitleDir();
    final cached = Directory(dir.path)
        .listSync()
        .whereType<File>()
        .where((f) => p.basenameWithoutExtension(f.path) == sub.fileId)
        .toList();
    if (cached.isNotEmpty) return cached.first.path;

    return hasApiKey ? _downloadApiKey(sub, dir) : _downloadLegacy(sub, dir);
  }

  Future<String?> _downloadApiKey(SubtitleResult sub, Directory dir) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      // Step 1: resolve a one-time download link for this file id.
      final req = await client.postUrl(Uri.parse('$_apiBase/download'));
      req.headers.set('Api-Key', _apiKey);
      req.headers.set('User-Agent', _userAgent);
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('Accept', 'application/json');
      req.write(jsonEncode({'file_id': int.tryParse(sub.fileId) ?? sub.fileId}));
      final res = await req.close().timeout(const Duration(seconds: 15));
      final body = await res.transform(const Utf8Decoder(allowMalformed: true)).join();
      debugPrint('[OpenSubtitles] /download -> ${res.statusCode}: $body');
      if (res.statusCode != 200) {
        throw SubtitleDownloadException(_apiErrorMessage(res.statusCode, body));
      }
      final data = jsonDecode(body) as Map<String, dynamic>;
      final link = data['link'] as String?;
      if (link == null) {
        throw SubtitleDownloadException(
          data['message'] as String? ?? 'OpenSubtitles did not return a download link.',
        );
      }

      // Step 2: fetch the actual subtitle file (plain text, not zipped).
      final fileReq = await client.getUrl(Uri.parse(link));
      final fileRes = await fileReq.close().timeout(const Duration(seconds: 30));
      if (fileRes.statusCode != 200) {
        throw SubtitleDownloadException('File download failed (HTTP ${fileRes.statusCode}).');
      }
      final ext = p.extension(sub.fileName).isNotEmpty ? p.extension(sub.fileName) : '.srt';
      final outPath = p.join(dir.path, '${sub.fileId}$ext');
      final sink = File(outPath).openWrite();
      await fileRes.pipe(sink);
      await sink.close();
      return outPath;
    } finally {
      client.close();
    }
  }

  /// Turns OpenSubtitles' HTTP status + JSON body into a message that
  /// actually explains what went wrong, instead of a generic "failed".
  String _apiErrorMessage(int status, String body) {
    String? serverMessage;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        serverMessage = decoded['message'] as String? ?? decoded['error'] as String?;
      }
    } catch (_) {}

    switch (status) {
      case 401:
        return 'Invalid API key — check the key pasted in Settings.';
      case 403:
        return serverMessage ?? 'API key rejected (403). It may not be approved yet.';
      case 406:
        return serverMessage ??
            'Daily download quota used up for this key (OpenSubtitles free tier: ~20-100/day).';
      case 429:
        return 'Rate limited by OpenSubtitles — wait a bit and try again.';
      default:
        return serverMessage ?? 'OpenSubtitles returned HTTP $status.';
    }
  }

  Future<String?> _downloadLegacy(SubtitleResult sub, Directory dir) async {
    final zipUrl = sub.legacyZipUrl;
    if (zipUrl == null || zipUrl.isEmpty) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse(zipUrl));
      req.headers.set('X-User-Agent', 'TemporaryUserAgent');
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) return null;

      final builder = BytesBuilder();
      await for (final chunk in res) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();

      final archive = ZipDecoder().decodeBytes(bytes);
      const exts = {'.srt', '.vtt', '.ass', '.ssa', '.sub'};
      for (final file in archive) {
        if (!file.isFile) continue;
        final lower = file.name.toLowerCase();
        if (exts.any(lower.endsWith)) {
          final ext = lower.contains('.') ? '.${lower.split('.').last}' : '.srt';
          final outPath = p.join(dir.path, '${sub.fileId}$ext');
          File(outPath).writeAsBytesSync(file.content as List<int>);
          return outPath;
        }
      }
      return null;
    } finally {
      client.close();
    }
  }

  /// Removes cached subtitle files that no longer belong to any video (the
  /// caller passes the set of file paths still referenced in the database).
  /// Also sweeps away the old temp-dir subtitles from before this cache
  /// existed, since they're no longer written there.
  Future<void> cleanupOrphaned(Set<String> referencedPaths) async {
    try {
      final dir = await _subtitleDir();
      if (dir.existsSync()) {
        for (final f in dir.listSync().whereType<File>()) {
          if (!referencedPaths.contains(f.path)) {
            try {
              f.deleteSync();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}

    try {
      final temp = Directory.systemTemp;
      if (temp.existsSync()) {
        for (final f in temp.listSync().whereType<File>()) {
          if (p.basename(f.path).startsWith('vistream_sub_')) {
            try {
              f.deleteSync();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
  }
}
