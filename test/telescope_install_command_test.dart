import 'dart:async';
import 'dart:io';

import 'package:dox_annotation/install.dart';
import 'package:dox_telescope/commands.dart';
import 'package:test/test.dart';

/// records the `dart` commands, runs nothing
class FakeRunner extends ProcessRunner {
  final List<String> calls = <String>[];

  @override
  Future<int> run(String executable, List<String> args, String folder) async {
    calls.add(args.join(' '));
    return 0;
  }
}

void main() {
  late Directory root;
  late FakeRunner runner;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dox_telescope_install_');
    File('${root.path}/pubspec.yaml').writeAsStringSync(
      'name: my_app\n\ndependencies:\n  dox_core: ^3.1.0\n'
      '  dox_migration: ^3.1.0\n  dox_builder: ^3.1.0\n',
    );
    File('${root.path}/.env').writeAsStringSync('APP_PORT=3100\n');
    runner = FakeRunner();
    exitCode = 0;
  });

  tearDown(() {
    exitCode = 0;
    root.deleteSync(recursive: true);
  });

  String read(String path) => File('${root.path}/$path').readAsStringSync();

  List<String> migrations() {
    Directory folder = Directory('${root.path}/db/migration');
    if (!folder.existsSync()) return <String>[];
    return <String>[
      for (FileSystemEntity f in folder.listSync()) f.uri.pathSegments.last,
    ];
  }

  Future<void> install(List<String> args) {
    return TelescopeInstallCommand(root: root, runner: runner).run(args);
  }

  /// what the install prints
  Future<String> output(List<String> args) async {
    StringBuffer out = StringBuffer();
    await runZoned(
      () => install(args),
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          out.writeln(line);
        },
      ),
    );
    return out.toString();
  }

  void write(String path, String text) {
    File(path.startsWith('/') ? path : '${root.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  /// every file of the app and its text
  Map<String, String> snapshot() {
    Map<String, String> files = <String, String>{};
    for (FileSystemEntity f in root.listSync(recursive: true)) {
      if (f is File) files[f.path] = f.readAsStringSync();
    }
    return files;
  }

  test('writes the config, the provider and the migration', () async {
    await install(<String>[]);
    expect(exitCode, 0);
    expect(runner.calls, <String>[
      'pub add --dev build_runner',
      'run build_runner build',
    ]);
    expect(
      read('lib/config/telescope.dart'),
      contains('TelescopeConfig telescopeConfig = TelescopeConfig('),
    );
    expect(
      read('lib/providers/telescope_provider.dart'),
      allOf(
        contains("import 'package:my_app/config/telescope.dart';"),
        contains('AppTelescopeProvider extends TelescopeProvider'),
        contains('super(telescopeConfig)'),
      ),
    );
    List<String> files = migrations();
    expect(files, hasLength(1));
    expect(files.single, endsWith('_create_telescope_tables.dart'));
    expect(read('db/migration/${files.single}'), TelescopeTableCommand.source);
  });

  test('a second run changes nothing and writes the migration once', () async {
    await install(<String>[]);
    File('${root.path}/lib/config/telescope.dart').writeAsStringSync('mine');
    Map<String, String> before = snapshot();
    await install(<String>[]);
    expect(exitCode, 0);
    expect(snapshot(), before);
    expect(migrations(), hasLength(1));
  });

  test('no migration without dox_migration', () async {
    File('${root.path}/pubspec.yaml')
        .writeAsStringSync('name: my_app\ndependencies:\n  dox_core: ^3.1.0\n');
    await install(<String>[]);
    expect(exitCode, 0);
    expect(migrations(), isEmpty);
    expect(read('lib/providers/telescope_provider.dart'), isNotEmpty);
  });

  test('an unknown option stops with exit code 1 and writes nothing', () async {
    for (List<String> args in <List<String>>[
      <String>['--connection=x'],
      <String>['telescope'],
    ]) {
      Map<String, String> before = snapshot();
      await install(args);
      expect(exitCode, 1, reason: '$args');
      expect(runner.calls, isEmpty, reason: '$args');
      expect(snapshot(), before, reason: '$args');
      exitCode = 0;
    }
  });

  test('the summary has the next steps and the port of .env', () async {
    String out = await output(<String>[]);
    expect(out, contains('created  lib/config/telescope.dart'));
    expect(out, contains('Make the Telescope tables: `dox migrate`.'));
    expect(out, contains('open http://127.0.0.1:3100/telescope'));
    expect(out, isNot(contains('dev_dependencies')));
  });

  test('the port is read like dox_core reads .env', () {
    String port(String? env) {
      File file = File('${root.path}/.env');
      if (env == null) {
        file.deleteSync();
      } else {
        file.writeAsStringSync(env);
      }
      return TelescopeInstallCommand.port(root);
    }

    expect(port('APP_PORT="4000"\n'), '4000');
    expect(port("APP_PORT='4001' # note\n"), '4001');
    expect(port('export APP_PORT=4100\n'), '4100');
    expect(port('APP_PORT=1\nAPP_PORT=4200\n'), '4200');
    expect(port('# APP_PORT=9\nAPP_ENV=x\n'), '3000');
    expect(port('APP_PORT=\n'), '3000');
    expect(port(null), '3000');
  });

  test('an older telescope migration is kept', () async {
    write('db/migration/2025_01_01_000000_create_telescope_tables.dart', 'old');
    String out = await output(<String>[]);
    expect(migrations(), <String>[
      '2025_01_01_000000_create_telescope_tables.dart',
    ]);
    expect(out, contains('skipped  create_telescope_tables migration'));
  });

  test('without dox_migration: deps added, no migration, a hint', () async {
    write('pubspec.yaml', 'name: my_app\ndependencies:\n  dox_orm: ^3.1.0\n');
    String out = await output(<String>[]);
    expect(exitCode, 0);
    expect(runner.calls, <String>[
      'pub add dox_core',
      'pub add --dev dox_builder',
      'pub add --dev build_runner',
      'run build_runner build',
    ]);
    expect(migrations(), isEmpty);
    expect(out, contains('skipped  create_telescope_tables migration'));
    expect(out, contains('Run `dox add orm` first'));
    expect(out, isNot(contains('`dox migrate`')));
  });

  test('a provider elsewhere in lib/ is kept', () async {
    write(
      'lib/app/telescope.dart',
      'class MyTelescope extends TelescopeProvider {}\n',
    );
    String out = await output(<String>[]);
    expect(
      File('${root.path}/lib/providers/telescope_provider.dart').existsSync(),
      isFalse,
    );
    expect(
      out,
      contains(
        'skipped  lib/providers/telescope_provider.dart '
        '(provider already in lib/app/telescope.dart)',
      ),
    );
  });

  test('dox_telescope in dev_dependencies gets a warning', () async {
    write(
      'pubspec.yaml',
      'name: my_app\ndependencies:\n  dox_core: ^3.1.0\n'
          '  dox_migration: ^3.1.0\ndev_dependencies:\n'
          '  dox_builder: ^3.1.0\n  dox_telescope: ^0.0.1\n',
    );
    String out = await output(<String>[]);
    expect(out, contains('Move dox_telescope from dev_dependencies'));
  });

  test('an existing config: its path, or a hint', () async {
    write(
      'lib/config/telescope.dart',
      "TelescopeConfig(\n  // path: '/x',\n  path: '/debug/tel',\n)",
    );
    expect(
      await output(<String>[]),
      contains('open http://127.0.0.1:3100/debug/tel\n'),
    );
    write('lib/config/telescope.dart', 'TelescopeConfig()');
    String out = await output(<String>[]);
    expect(out, contains('the `path` of your Telescope config'));
    expect(out, isNot(contains('3100/telescope')));
  });

  test('the templates have the imports they need', () {
    String config = TelescopeInstallCommand.telescopeConfig;
    expect(
      RegExp(
        r'^import .*$',
        multiLine: true,
      ).allMatches(config).map((Match m) => m.group(0)),
      <String>["import 'package:dox_telescope/dox_telescope.dart';"],
    );
    // the commented options name the imports they need
    expect(config, contains("`import 'package:dox_core/dox_core.dart';`"));
    expect(config, contains("`import 'package:dox_auth/dox_auth.dart';`"));
    expect(
      TelescopeInstallCommand.telescopeProvider('my_app'),
      allOf(
        contains("import 'package:dox_telescope/dox_telescope.dart';"),
        contains("import 'package:my_app/config/telescope.dart';"),
      ),
    );
  });
}
