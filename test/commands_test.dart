import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox_core/command.dart';
import 'package:dox_core/dox_core.dart' show Env;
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
      'telescope:list',
      'telescope:show',
      'replay',
      'telescope:pause',
      'telescope:resume',
      'telescope:monitor',
      'telescope:unmonitor',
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

  group('telescope:list and telescope:show', () {
    late DBDriver db;
    late TelescopeStore store;
    late Map<String, String> envBefore;

    setUp(() async {
      envBefore = Env().env;
      Env().env = <String, String>{'APP_ENV': 'local'};
      SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
      db = SqlQueryBuilder().getDBDriver();
      await remakeTables('sqlite');
      store = TelescopeStore(null);
      // the default of dox_orm: its SQL log must not get into the JSON
      SqlQueryBuilder().debug = true;
    });

    tearDown(() {
      expect(SqlQueryBuilder().debug, isTrue);
      SqlQueryBuilder().debug = false;
      Env().env = envBefore;
    });

    /// what [command] prints
    Future<String> output(Command command, List<String> args) async {
      StringBuffer out = StringBuffer();
      await runZoned(
        () => command.run(args),
        zoneSpecification: ZoneSpecification(
          print: (Zone a, ZoneDelegate b, Zone c, String line) =>
              out.writeln(line),
        ),
      );
      return out.toString().trim();
    }

    Future<Map<String, dynamic>> json(
      Command command,
      List<String> args,
    ) async => jsonDecode(await output(command, args)) as Map<String, dynamic>;

    IncomingEntry make(
      EntryType type,
      Map<String, Object?> content,
      int startMs, {
      int? ms,
      String? hash,
      List<String>? tags,
    }) => IncomingEntry(
      type,
      content,
      batchId: 'b1',
      familyHash: hash,
      tags: tags,
      times: <String, Object?>{
        'start_us': 1000000 + startMs * 1000,
        if (ms != null) 'duration_us': ms * 1000,
      },
    );

    test('list prints the types, then the entries that match', () async {
      await store.insert(<IncomingEntry>[
        for (int status in <int>[200, 500, 500])
          make(
            EntryType.request,
            <String, Object?>{'method': 'GET', 'uri': '/a', 'status': status},
            0,
            ms: 5,
          ),
      ]);
      expect(
        await json(TelescopeListCommand(driver: db), <String>[]),
        <String, dynamic>{
          'paused': false,
          'types': <String, dynamic>{'requests': 3},
        },
      );
      Map<String, dynamic> out = await json(
        TelescopeListCommand(driver: db),
        <String>['requests', '--search=status:500', '--limit=1'],
      );
      expect(out['total'], 2);
      Map<String, dynamic> first =
          (out['entries'] as List<dynamic>).single as Map<String, dynamic>;
      expect(first['label'], 'GET /a');
      expect(first['duration_ms'], 5);
      expect(first['error'], true);
    });

    test('show prints the entry and the trace of its batch', () async {
      IncomingEntry error = make(
        EntryType.exception,
        <String, Object?>{'class': 'StateError', 'message': 'boom'},
        90,
        hash: 'e1',
        tags: <String>['x:1'],
      );
      Map<String, Object?> sql = <String, Object?>{
        'sql': 'select * from posts',
      };
      await store.insert(<IncomingEntry>[
        make(EntryType.query, sql, 10, ms: 10, hash: 'q1'),
        make(EntryType.query, sql, 20, ms: 20, hash: 'q1'),
        make(EntryType.redis, <String, Object?>{'command': 'get a'}, 50, ms: 5),
        error,
        make(
          EntryType.request,
          <String, Object?>{'method': 'GET', 'uri': '/a', 'status': 500},
          0,
          ms: 100,
        ),
      ]);
      Map<String, dynamic> out = await json(
        TelescopeShowCommand(driver: db),
        <String>[error.uuid],
      );
      Map<String, dynamic> entry = out['entry'] as Map<String, dynamic>;
      expect(entry['content'], containsPair('message', 'boom'));
      expect(entry['tags'], <String>['x:1']);
      expect(entry['occurrences'], 1);
      Map<String, dynamic> trace = out['trace'] as Map<String, dynamic>;
      expect((trace['root'] as Map<String, dynamic>)['label'], 'GET /a');
      expect(trace['total_ms'], 100);
      expect(trace['time_ms'], <String, num>{
        'query': 30,
        'http': 0,
        'redis': 5,
        'app': 65,
      });
      expect(trace['queries'], 2);
      expect(trace['errors'], 2);
      expect((trace['slowest'] as Map<String, dynamic>)['duration_ms'], 20);
      List<dynamic> spans = trace['spans'] as List<dynamic>;
      expect(spans, hasLength(3));
      expect(spans.first, containsPair('count', 2));
      expect(spans.first, containsPair('duration_ms', 30));
      expect(spans.first, containsPair('start_ms', 10));
      expect(spans.last, containsPair('error', true));
    });

    test('a long trace is cut, but keeps its errors', () async {
      IncomingEntry last = make(EntryType.exception, <String, Object?>{
        'class': 'E',
      }, 900);
      await store.insert(<IncomingEntry>[
        for (int i = 0; i < TelescopeShowCommand.maxSpans + 5; i++)
          make(EntryType.log, <String, Object?>{'message': '$i'}, i),
        last,
      ]);
      Map<String, dynamic> trace =
          (await json(TelescopeShowCommand(driver: db), <String>[
                last.uuid,
              ]))['trace']
              as Map<String, dynamic>;
      List<dynamic> spans = trace['spans'] as List<dynamic>;
      expect(spans, hasLength(TelescopeShowCommand.maxSpans + 1));
      expect(spans.last, containsPair('id', last.uuid));
      expect(trace['spans_left_out'], 5);
    });

    test('a group shows the id of its slow run', () async {
      Map<String, Object?> sql(bool slow) => <String, Object?>{
        'sql': 'select * from posts',
        'slow': slow,
      };
      IncomingEntry slow = make(
        EntryType.query,
        sql(true),
        20,
        ms: 300,
        hash: 'q1',
      );
      await store.insert(<IncomingEntry>[
        make(EntryType.query, sql(false), 10, ms: 5, hash: 'q1'),
        slow,
      ]);
      Map<String, dynamic> trace =
          (await json(TelescopeShowCommand(driver: db), <String>[
                slow.uuid,
              ]))['trace']
              as Map<String, dynamic>;
      Map<String, dynamic> span =
          (trace['spans'] as List<dynamic>).single as Map<String, dynamic>;
      expect(span['id'], slow.uuid);
      expect(span['slow'], true);
      expect(span['duration_ms'], 305);
      expect(span['start_ms'], 0);
    });

    test('a problem past the cap of a big batch shows', () async {
      IncomingEntry request = make(
        EntryType.request,
        <String, Object?>{'method': 'GET', 'uri': '/a', 'status': 500},
        0,
        ms: 5000,
      );
      IncomingEntry error = make(EntryType.exception, <String, Object?>{
        'class': 'E',
      }, 4000);
      IncomingEntry call = make(
        EntryType.httpClient,
        <String, Object?>{'method': 'GET', 'url': 'http://a/b', 'status': 503},
        3900,
        ms: 5,
        tags: <String>['status:503'],
      );
      IncomingEntry log = make(
        EntryType.log,
        <String, Object?>{'level': 'error', 'message': 'x'},
        3950,
        tags: <String>['error'],
      );
      await store.insert(<IncomingEntry>[
        for (int i = 0; i < TelescopeStore.batchCap + 50; i++)
          make(EntryType.log, <String, Object?>{'message': '$i'}, i),
        // more slow queries than the limit, before the errors
        for (int i = 0; i < TelescopeStore.problemCap + 20; i++)
          make(
            EntryType.query,
            <String, Object?>{'sql': 'select $i', 'slow': true},
            2000 + i,
            ms: 200,
            tags: <String>['slow'],
          ),
        call,
        log,
        error,
        request,
      ]);
      Map<String, dynamic> trace =
          (await json(TelescopeShowCommand(driver: db), <String>[
                request.uuid,
              ]))['trace']
              as Map<String, dynamic>;
      List<Object?> ids = <Object?>[
        for (dynamic s in trace['spans'] as List<dynamic>)
          (s as Map<String, dynamic>)['id'],
      ];
      expect(ids, containsAll(<String>[error.uuid, call.uuid, log.uuid]));
      expect(trace['errors'], 4);
      expect(
        trace['entries_read'],
        TelescopeStore.batchCap + TelescopeStore.problemCap + 4,
      );
      expect(
        trace['entries_total'],
        TelescopeStore.batchCap + TelescopeStore.problemCap + 74,
      );
    });

    test('a dump shows its value in the list', () async {
      await store.insert(<IncomingEntry>[
        make(EntryType.dump, <String, Object?>{'dump': 'my value'}, 0),
      ]);
      Map<String, dynamic> out = await json(
        TelescopeListCommand(driver: db),
        <String>['dumps'],
      );
      expect(
        (out['entries'] as List<dynamic>).single,
        containsPair('detail', 'my value'),
      );
    });

    test('an entry alone has no trace', () async {
      IncomingEntry log = make(EntryType.log, <String, Object?>{}, 0);
      await store.insert(<IncomingEntry>[log]);
      Map<String, dynamic> out = await json(
        TelescopeShowCommand(driver: db),
        <String>[log.uuid],
      );
      expect(out.keys, <String>['entry']);
    });

    test('--only filters the spans, not the totals', () async {
      IncomingEntry error = make(EntryType.exception, <String, Object?>{
        'class': 'E',
      }, 50);
      await store.insert(<IncomingEntry>[
        make(EntryType.query, <String, Object?>{'sql': 'select 1'}, 10, ms: 9),
        make(EntryType.log, <String, Object?>{'message': 'x'}, 20),
        error,
      ]);
      Future<Map<String, dynamic>> trace(String only) async =>
          (await json(TelescopeShowCommand(driver: db), <String>[
                '--only=$only',
                error.uuid,
              ]))['trace']
              as Map<String, dynamic>;
      for (var (String only, String type) in <(String, String)>[
        ('queries', 'queries'),
        ('logs', 'logs'),
        ('errors', 'exceptions'),
      ]) {
        Map<String, dynamic> t = await trace(only);
        expect(t['queries'], 1);
        expect(t['errors'], 1);
        expect(t.containsKey('spans_left_out'), isFalse);
        expect(
          (t['spans'] as List<dynamic>).single,
          containsPair('type', type),
        );
      }
      expect((await trace('redis'))['spans'], isEmpty);
    });

    test('pause and resume set the switch of the dashboard', () async {
      await output(TelescopePauseCommand(driver: db), <String>[]);
      expect((await store.state()).$1, isTrue);
      expect(
        (await json(TelescopeListCommand(driver: db), <String>[]))['paused'],
        isTrue,
      );
      await output(TelescopeResumeCommand(driver: db), <String>[]);
      expect((await store.state()).$1, isFalse);
      await output(TelescopePauseCommand(driver: db), <String>['x']);
      expect(exitCode, 1);
      expect((await store.state()).$1, isFalse);
    });

    test('monitor and unmonitor change the tags', () async {
      await store.setPaused(true);
      for (String tag in <String>['b', 'Auth:12', 'b']) {
        await output(TelescopeMonitorCommand(driver: db), <String>[tag]);
      }
      expect(
        await json(TelescopeMonitorCommand(driver: db), <String>[]),
        <String, dynamic>{
          'tags': <String>['Auth:12', 'b'],
        },
      );
      await output(TelescopeUnmonitorCommand(driver: db), <String>['b']);
      expect((await store.state()).$2, <String>{'Auth:12'});
      expect(exitCode, 0);
      // the pause switch is a row of the same table
      for (String tag in <String>['b', '', TelescopeStore.pausedTag]) {
        exitCode = 0;
        await output(TelescopeUnmonitorCommand(driver: db), <String>[tag]);
        expect(exitCode, 1, reason: tag);
      }
      expect((await store.state()).$1, isTrue);
    });

    test('an option can come before the type', () async {
      Map<String, dynamic> out = await json(
        TelescopeListCommand(driver: db),
        <String>['--limit=5', 'logs'],
      );
      expect(out['total'], 0);
    });

    test('a failure prints nothing to stdout', () async {
      await TelescopeTables.down(Schema(db));
      expect(
        await output(TelescopeListCommand(driver: db), <String>['logs']),
        isEmpty,
      );
      expect(exitCode, 1);
      exitCode = 0;
      await output(TelescopePauseCommand(driver: db), <String>[]);
      expect(exitCode, 1);
      String missing = '${folder.path}/none.sqlite';
      exitCode = 0;
      await output(TelescopeListCommand(), <String>['--url=sqlite://$missing']);
      expect(exitCode, 1);
      expect(File(missing).existsSync(), isFalse);
    });

    test('a wrong argument fails', () async {
      for (List<String> args in <List<String>>[
        <String>['nope'],
        <String>['logs', '--limit=0'],
        <String>['logs', '--nope'],
        <String>['--limit=5'],
        <String>['logs', 'queries'],
        <String>['logs', '--search="${'a' * 220}"'],
        <String>['logs', '--search=${'info ' * 8}absent'],
      ]) {
        exitCode = 0;
        expect(await output(TelescopeListCommand(driver: db), args), isEmpty);
        expect(exitCode, 1, reason: '$args');
      }
      for (List<String> args in <List<String>>[
        <String>[],
        <String>['missing'],
        <String>['missing', '--only=nope'],
        <String>['missing', '--nope'],
        <String>['a', 'b'],
      ]) {
        exitCode = 0;
        await output(TelescopeShowCommand(driver: db), args);
        expect(exitCode, 1, reason: '$args');
      }
    });

    test('they do not run outside the local environments', () async {
      await store.insert(<IncomingEntry>[
        make(EntryType.log, <String, Object?>{'message': 'private'}, 0),
      ]);
      for (String name in <String>['production', '']) {
        Env().env = <String, String>{'APP_ENV': name};
        exitCode = 0;
        String out = await output(TelescopeListCommand(driver: db), <String>[
          'logs',
        ]);
        expect(exitCode, 1);
        expect(out, isNot(contains('private')));
      }
    });
  });
}
