import 'dart:io';

import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/store.dart';

/// SQLite always runs. Postgres runs when `PG_PORT` is set, MySQL when
/// `MYSQL_PORT` is set.
Map<String, String> env = Platform.environment;

DatabaseConfig dbConfig = DatabaseConfig(
  connection: 'sqlite',
  connections: <String, ConnectionConfig>{
    'sqlite': ConnectionConfig(
      driver: Driver.sqlite,
      database: ':memory:',
      debug: false,
    ),
    // the Telescope connection of the tests: an own database
    'telescope': ConnectionConfig(
      driver: Driver.sqlite,
      database: ':memory:',
      debug: false,
    ),
    'postgres': ConnectionConfig(
      driver: Driver.postgres,
      host: '127.0.0.1',
      port: int.parse(env['PG_PORT'] ?? '5432'),
      user: 'postgres',
      password: 'postgres',
      database: 'postgres',
      debug: false,
    ),
    'mysql': ConnectionConfig(
      driver: Driver.mysql,
      host: '127.0.0.1',
      port: int.parse(env['MYSQL_PORT'] ?? '3306'),
      user: env['MYSQL_USER'] ?? 'root',
      password: env['MYSQL_PASSWORD'] ?? 'password',
      database: env['MYSQL_DATABASE'] ?? 'dox_test',
      debug: false,
    ),
  },
);

/// the Telescope connections the tests run on
List<String> get connections => <String>[
  'telescope',
  if (env['PG_PORT'] != null) 'postgres',
  if (env['MYSQL_PORT'] != null) 'mysql',
];

/// The connection of the HTTP tests: `TELESCOPE_TEST_CONNECTION`
/// (`telescope` is SQLite, or `postgres`, or `mysql`).
String get testConnection => env['TELESCOPE_TEST_CONNECTION'] ?? 'telescope';

/// Remake the Telescope tables on [connection].
Future<void> remakeTables(String connection) async {
  Schema schema = Schema(SqlQueryBuilder().getDBDriver(connection));
  await TelescopeTables.down(schema);
  await TelescopeTables.up(schema);
}

/// a config for tests: on, on [connection], open dashboard, fast flush
TelescopeConfig testConfig(
  String connection, {
  List<Watcher>? watchers,
  EntryFilter? filter,
  BatchFilter? filterBatch,
  EntryTagger? tag,
  int maxContentBytes = 16 * 1024,
}) => TelescopeConfig(
  enabled: true,
  connection: connection,
  authorize: allowAll,
  watchers: watchers,
  filter: filter ?? keepAll,
  filterBatch: filterBatch,
  tag: tag,
  maxContentBytes: maxContentBytes,
  flushInterval: const Duration(milliseconds: 5),
);

bool allowAll(DoxRequest req) => true;

bool keepAll(IncomingEntry entry) => true;

/// every stored entry of [type] on [connection], oldest first
Future<List<StoredEntry>> stored(String connection, EntryType type) async {
  await Telescope.flush();
  List<StoredEntry> all = await TelescopeStore(connection)
      .list(type, perPage: 1000);
  return all.reversed.toList();
}

/// the label of a tab with its count, as the dashboard prints it
String tabLabel(String label, int count) => '$label<b class="n">$count</b>';

/// [content] without the times of the timeline (`start_us`,
/// `duration_us`), which change on each run
Map<String, Object?> withoutTimes(Map<String, Object?> content) =>
    <String, Object?>{...content}
      ..remove('start_us')
      ..remove('duration_us');

/// [json] without the times of the timeline
String? jsonWithoutTimes(String? json) =>
    json?.replaceAll(RegExp(r',"(start_us|duration_us)":\d+'), '');
