import 'dart:io';

import 'package:dox_core/command.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/commands.dart';
import 'package:dox_telescope/dox_telescope.dart';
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
}
