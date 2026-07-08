import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:vistream/models/db_models.dart';
import 'package:vistream/repositories/app_repositories.dart';
import 'package:vistream/services/database_service.dart';

void main() {
  late PlaylistRepository repo;

  setUp(() async {
    await DatabaseService.instance.init(pathOverride: inMemoryDatabasePath);
    repo = PlaylistRepository();
  });

  tearDown(() async {
    await DatabaseService.instance.close();
  });

  test('createLocalPlaylist starts empty with no cover', () async {
    final id = await repo.createLocalPlaylist('My Mix', syntheticKey: 'k1');
    final row = await repo.findById(id);
    expect(row, isNotNull);
    expect(row!.title, 'My Mix');
    expect(row.totalVideos, 0);
    expect(row.thumbnail, isNull);
    expect(row.isLocal, isTrue);
  });

  test('addVideoToPlaylist sets cover from the first video only', () async {
    final id = await repo.createLocalPlaylist('Mix', syntheticKey: 'k2');

    final firstAdded = await repo.addVideoToPlaylist(
      id,
      sourceKey: 'C:/a.mp4',
      title: 'A',
      thumbnail: '/thumbs/a.jpg',
    );
    expect(firstAdded, isTrue);

    final secondAdded = await repo.addVideoToPlaylist(
      id,
      sourceKey: 'C:/b.mp4',
      title: 'B',
      thumbnail: '/thumbs/b.jpg',
    );
    expect(secondAdded, isTrue);

    final row = await repo.findById(id);
    expect(row!.totalVideos, 2);
    // Cover stays the FIRST video's thumbnail, not the second's.
    expect(row.thumbnail, '/thumbs/a.jpg');
  });

  test('addVideoToPlaylist rejects a duplicate sourceKey', () async {
    final id = await repo.createLocalPlaylist('Mix', syntheticKey: 'k3');
    await repo.addVideoToPlaylist(id, sourceKey: 'C:/a.mp4', title: 'A');

    final duplicateAdded = await repo.addVideoToPlaylist(
      id,
      sourceKey: 'C:/a.mp4',
      title: 'A again',
    );
    expect(duplicateAdded, isFalse);

    final row = await repo.findById(id);
    expect(row!.totalVideos, 1); // not incremented by the rejected duplicate
  });

  test('addVideosToPlaylist skips duplicates within the batch and against existing rows', () async {
    final id = await repo.createLocalPlaylist('Mix', syntheticKey: 'k4');
    await repo.addVideoToPlaylist(
      id,
      sourceKey: 'C:/a.mp4',
      title: 'A',
      thumbnail: '/thumbs/a.jpg',
    );

    final added = await repo.addVideosToPlaylist(id, [
      (sourceKey: 'C:/a.mp4', title: 'A dupe', thumbnail: null), // already in playlist
      (sourceKey: 'C:/b.mp4', title: 'B', thumbnail: null),
      (sourceKey: 'C:/b.mp4', title: 'B dupe within batch', thumbnail: null),
      (sourceKey: 'C:/c.mp4', title: 'C', thumbnail: null),
    ]);

    expect(added, 2); // only b.mp4 and c.mp4 are genuinely new
    final row = await repo.findById(id);
    expect(row!.totalVideos, 3); // a (pre-existing) + b + c
  });

  test('addVideosToPlaylist sets cover only when the playlist was empty', () async {
    final id = await repo.createLocalPlaylist('Mix', syntheticKey: 'k5');

    final added = await repo.addVideosToPlaylist(id, [
      (sourceKey: 'C:/a.mp4', title: 'A', thumbnail: '/thumbs/a.jpg'),
      (sourceKey: 'C:/b.mp4', title: 'B', thumbnail: '/thumbs/b.jpg'),
    ]);
    expect(added, 2);

    var row = await repo.findById(id);
    expect(row!.thumbnail, '/thumbs/a.jpg');

    // Adding more later must NOT overwrite the existing cover.
    await repo.addVideosToPlaylist(id, [
      (sourceKey: 'C:/c.mp4', title: 'C', thumbnail: '/thumbs/c.jpg'),
    ]);
    row = await repo.findById(id);
    expect(row!.thumbnail, '/thumbs/a.jpg');
    expect(row.totalVideos, 3);
  });

  test('removeVideoFromPlaylist re-sequences positions and recomputes the cover', () async {
    final id = await repo.createLocalPlaylist('Mix', syntheticKey: 'k6');
    await repo.addVideoToPlaylist(id, sourceKey: 'C:/a.mp4', title: 'A', thumbnail: '/a.jpg');
    await repo.addVideoToPlaylist(id, sourceKey: 'C:/b.mp4', title: 'B', thumbnail: '/b.jpg');
    await repo.addVideoToPlaylist(id, sourceKey: 'C:/c.mp4', title: 'C', thumbnail: '/c.jpg');

    final videos = (await repo.getPlaylistWithVideos(id))!.videos;
    final headRowId = videos.first.id!;

    await repo.removeVideoFromPlaylist(id, headRowId);

    final row = await repo.findById(id);
    expect(row!.totalVideos, 2);
    // The new head (B) becomes the cover after A is removed.
    expect(row.thumbnail, '/b.jpg');

    final remaining = (await repo.getPlaylistWithVideos(id))!.videos;
    expect(remaining.map((v) => v.position).toList(), [0, 1]);
  });

  test('removeVideoFromPlaylist clears the cover once the playlist is empty', () async {
    final id = await repo.createLocalPlaylist('Mix', syntheticKey: 'k7');
    await repo.addVideoToPlaylist(id, sourceKey: 'C:/a.mp4', title: 'A', thumbnail: '/a.jpg');
    final videos = (await repo.getPlaylistWithVideos(id))!.videos;

    await repo.removeVideoFromPlaylist(id, videos.first.id!);

    final row = await repo.findById(id);
    expect(row!.totalVideos, 0);
    expect(row.thumbnail, isNull);
  });

  test('firstVideoSourceKey returns the head video, or null when empty', () async {
    final id = await repo.createLocalPlaylist('Mix', syntheticKey: 'k8');
    expect(await repo.firstVideoSourceKey(id), isNull);

    await repo.addVideoToPlaylist(id, sourceKey: 'C:/a.mp4', title: 'A');
    await repo.addVideoToPlaylist(id, sourceKey: 'C:/b.mp4', title: 'B');

    expect(await repo.firstVideoSourceKey(id), 'C:/a.mp4');
  });

  test('listAll filters by source type (local vs youtube)', () async {
    await repo.createLocalPlaylist('Local One', syntheticKey: 'local:1');
    final localOnly = await repo.listAll(sourceType: PlaylistKind.local);
    final youtubeOnly = await repo.listAll(sourceType: PlaylistKind.youtube);

    expect(localOnly.map((p) => p.title), contains('Local One'));
    expect(youtubeOnly.map((p) => p.title), isNot(contains('Local One')));
  });
}
