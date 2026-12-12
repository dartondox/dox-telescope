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
}
