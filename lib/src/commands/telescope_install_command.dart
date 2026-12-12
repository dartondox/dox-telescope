import 'dart:io';

import 'package:dox_annotation/command.dart';
import 'package:dox_annotation/install.dart';
import 'package:dox_core/dox_core.dart' show Env;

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

    bool newConfig = installer.writeFile(
      'lib/config/telescope.dart',
      telescopeConfig,
    );
    String? provider = _providerFile(installer);
    if (provider == null) {
      installer.writeFile(
        'lib/providers/telescope_provider.dart',
        telescopeProvider(installer.appName),
      );
    } else {
      installer.note(
        provider == 'lib/providers/telescope_provider.dart'
            ? 'skipped  $provider (already there)'
            : 'skipped  lib/providers/telescope_provider.dart '
                  '(provider already in $provider)',
      );
    }
    bool migration = _addMigration(installer);

    await installer.buildRunner();
    String url = 'http://127.0.0.1:${port(installer.root)}';
    String? path = newConfig ? '/telescope' : _configPath(installer);
    installer.printSummary(<String>[
      if (_devOnly(installer))
        'Move dox_telescope from dev_dependencies to dependencies in '
            'pubspec.yaml: lib/ imports it.',
      if (migration)
        'Make the Telescope tables: `dox migrate`.'
      else
        'Telescope needs its tables. Run `dox add orm` first, then run '
            '`dox add telescope` again to get the migration.',
      if (path != null)
        'Start the app and open $url$path'
      else
        'Start the app and open $url with the `path` of your Telescope '
            'config (default /telescope).',
    ]);
  }

  /// the file under lib/ (relative to the app folder) that already has a
  /// `extends TelescopeProvider` class, or null
  String? _providerFile(Installer installer) {
    Directory lib = Directory('${installer.root.path}/lib');
    if (!lib.existsSync()) return null;
    RegExp provider = RegExp(r'\bextends\s+TelescopeProvider\b');
    for (FileSystemEntity file in lib.listSync(recursive: true)) {
      if (file is File &&
          file.path.endsWith('.dart') &&
          provider.hasMatch(file.readAsStringSync())) {
        return file.path.substring(installer.root.path.length + 1);
      }
    }
    return null;
  }

  /// the `path: '...'` of a config that is already there, or null
  String? _configPath(Installer installer) {
    File config = File('${installer.root.path}/lib/config/telescope.dart');
    RegExpMatch? path = RegExp(
      r'''^\s*path:\s*['"]([^'"$]+)['"]''',
      multiLine: true,
    ).firstMatch(config.readAsStringSync());
    return path?.group(1);
  }

  /// true when dox_telescope is in dev_dependencies only
  bool _devOnly(Installer installer) {
    String section = '';
    bool dev = false;
    File pubspec = File('${installer.root.path}/pubspec.yaml');
    for (String line in pubspec.readAsLinesSync()) {
      if (line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('#')) {
        section = line.split(':').first.trim();
      } else if (RegExp(r'^\s+dox_telescope\s*:').hasMatch(line)) {
        if (section == 'dependencies') return false;
        if (section == 'dev_dependencies') dev = true;
      }
    }
    return dev;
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

  /// `APP_PORT` of the `.env` of [root], read like dox_core reads it.
  /// 3000 (the default of dox_core) when it is missing or empty.
  static String port(Directory root) {
    File env = File('${root.path}/.env');
    if (!env.existsSync()) return '3000';
    String value = Env.parse(env.readAsStringSync())['APP_PORT'] ?? '';
    return value.isEmpty ? '3000' : value;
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

  // The path of the dashboard. Default: /telescope.
  // path: '/debug/telescope',

  // Entries older than this many hours are removed. 0 keeps them.
  // Default: 24.
  // pruneHours: 48,

  // At most this many entries are kept. 0 keeps all of them.
  // Default: 100000.
  // maxEntries: 10000,

  // Says who may open the dashboard. Without it, the dashboard opens
  // only in the local environments. DoxRequest and id() need
  // `import 'package:dox_core/dox_core.dart';`.
  // authorize: (DoxRequest req) => req.auth?.id() == 1,

  // Middleware of the dashboard routes, eg. AuthMiddleware(), so that
  // authorize can read req.auth. AuthMiddleware needs the dox_auth
  // package and `import 'package:dox_auth/dox_auth.dart';`.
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
