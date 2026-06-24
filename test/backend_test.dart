import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:vistream/repositories/library_store.dart';
import 'package:vistream/screens/screen_shared.dart';
import 'package:vistream/services/database_service.dart';

/// Backend tests run against an in-memory SQLite database via the FFI factory,
/// so they need no `path_provider` and leave nothing on disk.
void main() {
  late LibraryStore store;

  VideoItem local(String name, {String? path, int duration = 100}) {
    final p = path ?? 'C:\\Videos\\$name.mp4';
    return VideoItem(
      id: p,
      displayName: name,
      sourceType: VideoSourceType.local,
      filePath: p,
      durationSeconds: duration,
      resolution: '1920x1080',
    );
  }

  VideoItem network(String name, String url) {
    // The home screen stores the URL in `filePath` for network videos.
    return VideoItem(
      id: 'url_${url.hashCode}',
      displayName: name,
      sourceType: VideoSourceType.network,
      filePath: url,
    );
  }

  setUp(() async {
    await DatabaseService.instance.init(pathOverride: inMemoryDatabasePath);
    store = LibraryStore();
    await store.init();
  });

  tearDown(() async {
    await DatabaseService.instance.close();
  });

  group('Favorites', () {
    test('persists both local and network videos', () async {
      await store.addFavorite(local('Intro'));
      await store.addFavorite(network('Flutter Tut', 'https://youtu.be/abc'));

      final favorites = await store.loadFavorites();
      expect(favorites, hasLength(2));

      final net = favorites.firstWhere(
        (v) => v.sourceType == VideoSourceType.network,
      );
      // Network favorite keeps its URL playable via filePath.
      expect(net.filePath, 'https://youtu.be/abc');
    });

    test('adding the same video twice is idempotent', () async {
      final v = local('Intro');
      await store.addFavorite(v);
      await store.addFavorite(v);
      expect(await store.loadFavorites(), hasLength(1));
    });

    test('removeFavorite works for network videos (regression)', () async {
      final v = network('Reel', 'https://instagram.com/p/xyz');
      await store.addFavorite(v);
      expect(await store.loadFavorites(), hasLength(1));

      await store.removeFavorite(v);
      expect(await store.loadFavorites(), isEmpty);
    });
  });

  group('Watch Later', () {
    test('add, list and remove persist', () async {
      final a = local('A');
      final b = network('B', 'https://facebook.com/watch/123');
      await store.addWatchLater(a);
      await store.addWatchLater(b);
      expect(await store.loadWatchLater(), hasLength(2));

      await store.removeWatchLater(a);
      final remaining = await store.loadWatchLater();
      expect(remaining, hasLength(1));
      expect(remaining.single.sourceType, VideoSourceType.network);
    });
  });

  group('Recently Played', () {
    test('records and filters by source type', () async {
      await store.recordPlayback(local('Local One'));
      await store.recordPlayback(network('Net One', 'https://youtu.be/n1'));

      expect(await store.loadRecentlyPlayed(), hasLength(2));

      final networkOnly = await store.loadRecentlyPlayed(
        sourceType: VideoSourceType.network,
      );
      expect(networkOnly, hasLength(1));
      expect(networkOnly.single.displayName, 'Net One');
    });

    test('replaying a video does not duplicate the row', () async {
      final v = local('Repeat');
      await store.recordPlayback(v);
      await store.recordPlayback(v);
      expect(await store.loadRecentlyPlayed(), hasLength(1));
    });
  });

  group('Continue Watching', () {
    test('saves progress and exposes resume position', () async {
      final v = local('Movie', duration: 200);
      await store.saveProgress(v, positionSeconds: 50, durationSeconds: 200);

      final shelf = await store.loadContinueWatching();
      expect(shelf, hasLength(1));
      expect(shelf.single.progress, closeTo(0.25, 0.001));

      expect(await store.resumePosition(v), 50);
    });

    test('near-complete playback clears the resume entry', () async {
      final v = local('AlmostDone', duration: 100);
      await store.saveProgress(v, positionSeconds: 98, durationSeconds: 100);
      expect(await store.loadContinueWatching(), isEmpty);
      expect(await store.resumePosition(v), isNull);
    });
  });
}
