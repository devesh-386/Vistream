// ignore_for_file: avoid_print
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    r'C:\Users\deves\AppData\Roaming\com.example\video_player_desktop\vistream.db',
    options: OpenDatabaseOptions(readOnly: true),
  );

  // Schema
  print('\n══════════════════════════════════════');
  print('  DATABASE: vistream.db');
  print('══════════════════════════════════════\n');

  final tables = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
  );
  print('TABLES: ${tables.map((r) => r['name']).join(', ')}\n');

  // Schema version
  final ver = await db.rawQuery('PRAGMA user_version');
  print('Schema version: ${ver.first['user_version']}\n');

  // Row counts + sample data per table
  for (final t in tables) {
    final name = t['name'] as String;
    final count = (await db.rawQuery('SELECT COUNT(*) as c FROM "$name"')).first['c'];
    print('──────────────────────────────────────');
    print('TABLE: $name  ($count rows)');

    final cols = await db.rawQuery('PRAGMA table_info("$name")');
    print('  Columns: ${cols.map((c) => c['name']).join(', ')}');

    if ((count as int) > 0) {
      final rows = await db.rawQuery('SELECT * FROM "$name" LIMIT 5');
      print('  Sample rows:');
      for (final row in rows) {
        print('    $row');
      }
    }
    print('');
  }

  await db.close();
}
