import 'dart:io';

import 'package:dox_core/command.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/commands.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late Directory folder;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('dox_telescope_table_');
  });

  tearDown(() {
    exitCode = 0;
    folder.deleteSync(recursive: true);
  });

  test('the commands', () {
    expect(commands.map((Command c) => c.name), <String>[
      'telescope:install',
      'telescope:table',
      'telescope:prune',
      'telescope:clear',
    ]);
  });

  test('telescope:table writes the migration once', () async {
    TelescopeTableCommand command() =>
        TelescopeTableCommand(migrations: MigrationFile(folder: folder));
    await command().run(<String>[]);
    List<File> files = folder.listSync().whereType<File>().toList();
    expect(files, hasLength(1));
    expect(files.single.path, endsWith('_create_telescope_tables.dart'));
    expect(
      files.single.readAsStringSync(),
      contains('TelescopeTables.up(schema);'),
    );
    expect(exitCode, 0);
    await command().run(<String>[]);
    expect(folder.listSync(), hasLength(1));
    expect(exitCode, 1);
  });

  test('telescope:prune and telescope:clear', () async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    DBDriver db = SqlQueryBuilder().getDBDriver();
    await remakeTables('sqlite');
    TelescopeStore store = TelescopeStore(null);
    DateTime now = DateTime.now().toUtc();
    await store.insert(<IncomingEntry>[
      IncomingEntry(
        EntryType.log,
        <String, Object?>{},
        createdAt: now.subtract(const Duration(hours: 3)),
      ),
      IncomingEntry(EntryType.log, <String, Object?>{}, createdAt: now),
    ]);
    await TelescopePruneCommand(driver: db).run(<String>['--hours=2']);
    expect(await store.list(EntryType.log), hasLength(1));
    await TelescopePruneCommand(driver: db).run(<String>['--hours=x']);
    expect(exitCode, 1);
    exitCode = 0;
    await TelescopeClearCommand(driver: db).run(<String>[]);
    expect(await store.list(EntryType.log), isEmpty);
  });

  test('the commands use the driver they get, not the default', () async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    await remakeTables('sqlite');
    await remakeTables('telescope');
    IncomingEntry entry() => IncomingEntry(EntryType.log, <String, Object?>{});
    await TelescopeStore(null).insert(<IncomingEntry>[entry()]);
    await TelescopeStore('telescope').insert(<IncomingEntry>[entry()]);
    DBDriver other = SqlQueryBuilder().getDBDriver('telescope');
    await TelescopeClearCommand(driver: other).run(<String>[]);
    expect(await TelescopeStore('telescope').list(EntryType.log), isEmpty);
    expect(await TelescopeStore(null).list(EntryType.log), hasLength(1));
  });

  test('--url picks the database', () async {
    Directory dir = Directory.systemTemp.createTempSync('telescope_url_');
    addTearDown(() => dir.deleteSync(recursive: true));
    String file = '${dir.path}/t.sqlite';
    DBDriver db = ConnectionConfig(
      driver: Driver.sqlite,
      database: file,
      debug: false,
    ).createDriver();
    await TelescopeTables.up(Schema(db));
    await db.close();
    await TelescopeClearCommand().run(<String>['--url=sqlite://$file']);
    expect(exitCode, 0);
  });
}
