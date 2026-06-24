import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:vistream/repositories/library_store.dart';
import 'package:vistream/screens/screen_shared.dart';
import 'package:vistream/services/database_service.dart';
import 'package:vistream/services/ytdlp_service.dart';

/// Regression tests for the single-video YouTube metadata bug: a pasted URL
/// played but the catalog row kept the fallback name `youtu.be - <id>` forever,
/// because the Play path never re-persisted the enriched title and because the
/// in-memory id (`url_<hash>`) didn't match the DB-reconstructed id (the URL).
void main() {
  late LibraryStore store;

  const url = 'https://youtu.be/zPbrkmdcTfo?si=7j97XRjcBV-UBf_s';

  // The quick item the Play path builds now: id == url, derived thumbnail.
  VideoItem quick() => VideoItem(
        id: url,
        displayName: 'youtu.be - zPbrkmdcTfo', // _deriveName fallback
        sourceType: VideoSourceType.network,
        filePath: url,
        thumbnailPath: YtDlpService.deriveYoutubeThumb(url),
      );

  // The enriched item built after metadata resolves (same id == url).
  VideoItem enriched() => VideoItem(
        id: url,
        displayName: '1000 Players Simulate Civilization: Boys vs Girls',
        sourceType: VideoSourceType.network,
        filePath: url,
        thumbnailPath: 'https://i.ytimg.com/vi/zPbrkmdcTfo/maxresdefault.jpg',
        duration: '52:36',
        durationSeconds: 3156,
      );

  setUp(() async {
    await DatabaseService.instance.init(pathOverride: inMemoryDatabasePath);
    store = LibraryStore();
    await store.init();
  });

  tearDown(() async {
    await DatabaseService.instance.close();
  });

  test('enriched title overwrites the fallback in the videos catalog', () async {
    // 1. Play: persists the fallback-named row (the old behaviour).
    await store.recordPlayback(quick());
    var recent = await store.loadRecentlyPlayed();
    expect(recent.single.displayName, 'youtu.be - zPbrkmdcTfo',
        reason: 'play should first store the fallback name');

    // 2. Metadata resolves -> _updateVideoMetadata calls persistMetadata.
    await store.persistMetadata(enriched());

    // 3. Reload: the row must now carry the REAL title/thumbnail/duration,
    //    and must NOT have duplicated into a second row.
    recent = await store.loadRecentlyPlayed();
    expect(recent, hasLength(1), reason: 'must update in place, not duplicate');
    expect(recent.single.displayName,
        '1000 Players Simulate Civilization: Boys vs Girls');
    expect(recent.single.durationSeconds, 3156);
    expect(recent.single.thumbnailPath,
        'https://i.ytimg.com/vi/zPbrkmdcTfo/maxresdefault.jpg');
  });

  test('reloaded item id equals the enrich/source key (identity is unified)',
      () async {
    await store.recordPlayback(quick());
    final reloaded = (await store.loadRecentlyPlayed()).single;
    // The id the host matches on (== url) is the same string the DB reconstructs,
    // so a late metadata callback can still find this item after a reload.
    expect(reloaded.id, url);
    expect(reloaded.id, quick().id);
  });

  test('partial enrichment never nulls an existing title', () async {
    // Enrich fully first, then a thumbnail-only update must keep the title.
    await store.recordPlayback(quick());
    await store.persistMetadata(enriched());
    await store.persistMetadata(VideoItem(
      id: url,
      displayName: '1000 Players Simulate Civilization: Boys vs Girls',
      sourceType: VideoSourceType.network,
      filePath: url,
      thumbnailPath: 'https://i.ytimg.com/vi/zPbrkmdcTfo/hqdefault.jpg',
    ));
    final recent = (await store.loadRecentlyPlayed()).single;
    expect(recent.displayName,
        '1000 Players Simulate Civilization: Boys vs Girls');
    expect(recent.durationSeconds, 3156, reason: 'duration must survive');
  });
}
