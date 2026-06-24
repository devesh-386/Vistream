import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:vistream/services/database_service.dart';

/// Regression test for the v1→current upgrade crash.
///
/// The original `_onUpgrade` called `_onCreate` (which builds the *latest*
/// schema) for `oldVersion < 2`, then fell through into the `oldVersion < 3`
/// and `< 5` blocks, which re-ran `CREATE TABLE playlists` / `url_cache` on
/// tables that already existed — throwing "table already exists" and aborting
/// database open (so the app crashed on launch). The fix returns right after
/// `_onCreate`. This test builds a legacy v1 database and opens it through the
/// production service to prove the upgrade now completes cleanly.
void main() {
  test('upgrades a legacy v1 database to the current schema without crashing',
      () async {
    sqfliteFfiInit();
    final factory = databaseFactoryFfi;

    final dir = await Directory.systemTemp.createTemp('vistream_migration_');
    final path = '${dir.path}/legacy_v1.db';

    // Recreate the v1 "movie-rental" schema the upgrade is expected to drop.
    final legacy = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          for (final table in const [
            'users',
            'movies',
            'reviews',
            'favorites',
            'scene_bookmarks',
            'watch_history',
          ]) {
            await db.execute('CREATE TABLE $table (id INTEGER PRIMARY KEY)');
          }
        },
      ),
    );
    await legacy.close();

    // Open through the production service: this runs _onUpgrade(db, 1, 6).
    final db = await DatabaseService.instance.init(pathOverride: path);

    addTearDown(() async {
      await DatabaseService.instance.close();
      await dir.delete(recursive: true);
    });

    // The current video-centric schema must now be present.
    final tables = (await db.query(
      'sqlite_master',
      columns: ['name'],
      where: "type = 'table'",
    ))
        .map((r) => r['name'] as String)
        .toSet();

    expect(
      tables,
      containsAll(<String>[
        'videos',
        'playback_history',
        'favorites',
        'watch_later',
        'continue_watching',
        'playlists',
        'playlist_videos',
        'playlist_progress',
        'url_cache',
        'metadata_cache',
      ]),
    );

    // The legacy-only tables must be gone.
    expect(tables, isNot(contains('movies')));
    expect(tables, isNot(contains('users')));

    // The v6 column must exist (proves the schema is fully current).
    final historyCols = await db.rawQuery('PRAGMA table_info(playback_history)');
    expect(historyCols.map((c) => c['name']), contains('completed_at'));
  });
}
