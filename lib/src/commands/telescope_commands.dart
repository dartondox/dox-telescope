import 'dart:io';

import 'package:dox_core/command.dart';
import 'package:dox_core/dox_core.dart' show Env;
import 'package:dox_orm/dox_orm.dart';

import '../store.dart';

/// `dox telescope:table`: write a migration that makes the tables of
/// dox_telescope (`TelescopeTables`).
class TelescopeTableCommand extends Command {
  /// [migrations] is `MigrationFile()` (`db/migration`) by default
  TelescopeTableCommand({MigrationFile? migrations})
    : _migrations = migrations ?? MigrationFile();

  final MigrationFile _migrations;

  @override
  String get name => 'telescope:table';

  @override
  String get description => 'Create a migration for the Telescope tables';

  @override
  Future<void> run(List<String> args) async {
    if (args.isNotEmpty) {
      print('Unknown option "${args.first}". Usage: dox $usage');
      exitCode = 1;
      return;
    }
    String? path = _migrations.create(migrationName, source);
    if (path == null) {
      print('A create_telescope_tables migration is already in db/migration.');
      exitCode = 1;
      return;
    }
    String file = File(path).uri.pathSegments.last;
    print('\x1B[32m$file migration created successfully.\x1B[0m');
    print('Run `dox migrate` to make the tables.');
  }

  /// the name of the migration, after its time stamp
  static const String migrationName = 'create_telescope_tables';

  /// the migration file
  static const String source = '''
// ignore_for_file: file_names
import 'package:dox_migration/dox_migration.dart';
import 'package:dox_telescope/dox_telescope.dart';

/// The tables of dox_telescope.
class CreateTelescopeTables extends Migration {
  @override
  Future<void> up(Schema schema) async {
    await TelescopeTables.up(schema);
  }

  @override
  Future<void> down(Schema schema) async {
    await TelescopeTables.down(schema);
  }
}
''';
}

/// The database of the `dox` commands. The first one that is set:
/// `--url=<database url>`, the env key `TELESCOPE_DATABASE_URL` (for
/// tables on another connection than the default one), then the
/// database of the migrations: `DATABASE_URL`, or `DB_CONNECTION`,
/// `DB_HOST`, `DB_PORT`, `DB_USERNAME`, `DB_PASSWORD` and `DB_DATABASE`.
abstract class _TelescopeDbCommand extends Command {
  /// [driver] for tests; else one is opened from the options or `.env`
  _TelescopeDbCommand({this.driver});

  final DBDriver? driver;

  Future<void> work(TelescopeStore store, List<String> args);

  @override
  Future<void> run(List<String> args) async {
    List<String> rest = <String>[
      for (String a in args)
        if (!a.startsWith('--url=')) a,
    ];
    String? url;
    for (String a in args) {
      if (a.startsWith('--url=')) url = a.substring(6);
    }
    DBDriver? given = driver;
    DBDriver db;
    try {
      db = given ?? _config(url).createDriver();
    } on ArgumentError catch (error) {
      _fail('${error.message}');
      return;
    } on FormatException catch (error) {
      _fail('The database url is not valid: ${error.message}');
      return;
    } on UnsupportedError catch (error) {
      _fail('${error.message}');
      return;
    }
    // the store runs on the default connection: [db] for this command
    SqlQueryBuilder sql = SqlQueryBuilder();
    DBDriver? before = _defaultOf(sql);
    sql.dbDriver = db;
    try {
      await work(TelescopeStore(null), rest);
    } on ArgumentError catch (error) {
      print(error.message);
      exitCode = 1;
    } finally {
      if (before != null) sql.dbDriver = before;
      if (given == null) await db.close();
    }
  }

  void _fail(String message) {
    print(message);
    exitCode = 1;
  }

  static DBDriver? _defaultOf(SqlQueryBuilder sql) {
    try {
      return sql.dbDriver;
    } catch (_) {
      return null;
    }
  }

  static ConnectionConfig _config(String? url) {
    Env().load();
    String get(String key, String fallback) {
      String value = Env.get<String>(key);
      return value.isEmpty ? fallback : value;
    }

    String own = url ?? get('TELESCOPE_DATABASE_URL', '');
    if (own.isNotEmpty) return ConnectionConfig.fromUrl(own);
    // ponytail: the same keys as DbConnection.config of dox_migration,
    // which is not exported
    String main = get('DATABASE_URL', '');
    if (main.isNotEmpty) return ConnectionConfig.fromUrl(main);
    String name = get('DB_CONNECTION', 'sqlite');
    Driver driver = switch (name) {
      'mysql' => Driver.mysql,
      'postgres' => Driver.postgres,
      'sqlite' => Driver.sqlite,
      _ => throw ArgumentError(
        'DB_CONNECTION is "$name": use sqlite, postgres or mysql.',
      ),
    };
    bool mysql = driver == Driver.mysql;
    return ConnectionConfig(
      driver: driver,
      host: get('DB_HOST', 'localhost'),
      port: int.parse(get('DB_PORT', mysql ? '3306' : '5432')),
      user: get('DB_USERNAME', mysql ? 'root' : 'postgres'),
      password: get('DB_PASSWORD', mysql ? '' : 'postgres'),
      database: get(
        'DB_DATABASE',
        get('DB_NAME', driver == Driver.sqlite ? 'db/dox.sqlite' : 'dox'),
      ),
      debug: false,
    );
  }
}

/// `dox telescope:prune [--hours=24]`: remove the entries older than
/// the hours.
class TelescopePruneCommand extends _TelescopeDbCommand {
  TelescopePruneCommand({super.driver});

  @override
  String get name => 'telescope:prune';

  @override
  String get description => 'Remove old Telescope entries';

  @override
  String get usage => 'telescope:prune [--hours=24] [--url=<database url>]';

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    int hours = 24;
    for (String arg in args) {
      int? value = arg.startsWith('--hours=')
          ? int.tryParse(arg.substring(8))
          : null;
      if (value == null || value < 0) {
        throw ArgumentError('Usage: dox $usage');
      }
      hours = value;
    }
    await store.pruneBefore(
      DateTime.now().toUtc().subtract(Duration(hours: hours)),
    );
    print('Removed the Telescope entries older than $hours hours.');
  }
}

/// `dox telescope:clear`: remove every entry.
class TelescopeClearCommand extends _TelescopeDbCommand {
  TelescopeClearCommand({super.driver});

  @override
  String get name => 'telescope:clear';

  @override
  String get description => 'Remove all Telescope entries';

  @override
  String get usage => 'telescope:clear [--url=<database url>]';

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    if (args.isNotEmpty) throw ArgumentError('Usage: dox $usage');
    await store.clear();
    print('Removed all Telescope entries.');
  }
}
