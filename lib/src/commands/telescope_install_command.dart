import 'dart:io';

import 'package:dox_annotation/command.dart';
import 'package:dox_annotation/install.dart';

import 'telescope_commands.dart';

/// `dox telescope:install`. `dox add telescope` runs it. It sets up
/// Telescope in an app: the config, the provider and the migration of
/// the tables (the same as `dox telescope:table`).
/// It never overwrites a file, so it is safe to run twice.
class TelescopeInstallCommand extends Command {
  /// [root] is the app folder (the current folder by default). [runner]
  /// runs `dart`, tests pass a fake one.
  TelescopeInstallCommand({this.root, this.runner});

  final Directory? root;
  final ProcessRunner? runner;

  @override
  String get name => 'telescope:install';

  @override
  String get description => 'Set up Telescope in this app';

  @override
  Future<void> run(List<String> args) async {
    if (args.isNotEmpty) {
      print('Unknown option "${args.first}". Usage: dox $usage');
      exitCode = 1;
      return;
    }
    Installer installer = Installer(root: root, runner: runner);

    await installer.addDependency('dox_core');
    await installer.addDependency('dox_builder', dev: true);
    await installer.addDependency('build_runner', dev: true);

    installer.writeFile('lib/config/telescope.dart', telescopeConfig);
    installer.writeFile(
      'lib/providers/telescope_provider.dart',
      telescopeProvider(installer.appName),
    );
    bool migration = _addMigration(installer);

    await installer.buildRunner();
    installer.printSummary(<String>[
      if (migration)
        'Make the Telescope tables: `dox migrate`.'
      else
        'Telescope needs its tables. Run `dox add orm` first, then run '
            '`dox add telescope` again to get the migration.',
      'Start the app and open http://127.0.0.1:${_port(installer)}/telescope',
    ]);
  }

  /// writes the migration of the tables when the app has dox_migration.
  /// Returns true when the app has it.
  bool _addMigration(Installer installer) {
    String name = TelescopeTableCommand.migrationName;
    if (!installer.hasDependency('dox_migration')) {
      installer.note('skipped  $name migration (no dox_migration)');
      return false;
    }
    String? path = MigrationFile(
      folder: Directory('${installer.root.path}/db/migration'),
    ).create(name, TelescopeTableCommand.source);
    installer.note(
      path == null
          ? 'skipped  $name migration (already there)'
          : 'created  db/migration/${path.split(Platform.pathSeparator).last}',
    );
    return true;
  }

  /// `APP_PORT` of the app `.env`, else 3000 (the default of dox_core)
  String _port(Installer installer) {
    File env = File('${installer.root.path}/.env');
    if (!env.existsSync()) return '3000';
    RegExpMatch? port = RegExp(
      r'^[ \t]*APP_PORT[ \t]*=[ \t]*(\d+)',
      multiLine: true,
    ).firstMatch(env.readAsStringSync());
    return port?.group(1) ?? '3000';
  }

  /// `lib/config/telescope.dart`
  static const String telescopeConfig = '''
import 'package:dox_telescope/dox_telescope.dart';

/// Telescope settings
/// -------------------------------
/// Telescope records requests, queries, exceptions, jobs, logs and more,
/// and shows them at /telescope. It records only in the local
/// environments: `APP_ENV` is development, local, test or testing.
/// Remove the `//` of an option to change it. See the README of
/// dox_telescope for all the options.
TelescopeConfig telescopeConfig = TelescopeConfig(
  // Records only when true. Default: on in the local environments.
  // enabled: true,

  // The dox_orm connection of the tables. Default: the default
  // connection. Run the migration on that connection too.
  // connection: 'telescope',

  // The path of the dashboard.
  // path: '/telescope',

  // Entries older than this many hours are removed. 0 keeps them.
  // pruneHours: 24,

  // At most this many entries are kept. 0 keeps all of them.
  // maxEntries: 100000,

  // Says who may open the dashboard. Without it, the dashboard opens
  // only in the local environments.
  // authorize: (DoxRequest req) => req.auth?.id() == 1,

  // Middleware of the dashboard routes, eg. AuthMiddleware(), so that
  // authorize can read req.auth.
  // middleware: <Object>[AuthMiddleware()],

  // What Telescope records. Leave a watcher out to turn it off.
  // Default: defaultWatchers().
  // watchers: <Watcher>[RequestWatcher(), QueryWatcher(slowMs: 50)],
);
''';

  /// `lib/providers/telescope_provider.dart`
  static String telescopeProvider(String app) {
    return '''
import 'package:dox_telescope/dox_telescope.dart';
import 'package:$app/config/telescope.dart';

/// Telescope provider
/// --------------------------
/// Turns on Telescope in every isolate: the watchers and the dashboard.
/// When `enabled` is false it adds nothing.
/// (Dox finds every DoxProvider class, see lib/generated/container.g.dart).
class AppTelescopeProvider extends TelescopeProvider {
  AppTelescopeProvider() : super(telescopeConfig);
}
''';
  }
}
