import 'dart:convert';

import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/router/route_data.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/entry.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/recorder.dart';
import 'package:dox_telescope/src/shaper.dart';
import 'package:dox_telescope/src/startup_notice.dart';
import 'package:dox_telescope/src/dashboard/dashboard.dart';
import 'package:test/test.dart';

import 'support.dart';

class PingRouter extends Router {
  @override
  void register() {
    Route.get('ping', ping);
  }

  Future<String> ping(DoxRequest req) async {
    await QueryBuilder.query('SELECT 1');
    return 'pong';
  }
}

class PingEntry extends TelescopeEntry {
  const PingEntry();

  @override
  EntryType get type => EntryType.event;

  @override
  Map<String, Object?> toJson() => <String, Object?>{'summary': 'ping'};
}

AppConfig app(TelescopeConfig config) => AppConfig(
  appKey: 'k' * 32,
  routers: <Router>[PingRouter()],
  providers: <DoxProvider>[TelescopeProvider(config)],
);

void main() {
  setUpAll(() {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    // like a real server: entries outside a batch are kept too
    Dox().isWebServer = true;
  });

  tearDown(() async {
    await Telescope.stop();
    // each test starts its own app in this isolate
    Route().setRoutes(<RouteData>[]);
    Dox().doxProviders.clear();
  });

  test('off: no middleware, no listener, no route', () async {
    DoxTestClient client = await DoxTestClient.start(
      app(TelescopeConfig(enabled: false, authorize: allowAll)),
    );
    addTearDown(client.close);
    expect(Telescope.isOn, isFalse);
    expect(GlobalMiddleware.items, isEmpty);
    // no query listener: the ORM does not even start a stopwatch
    expect(SqlQueryBuilder().startQueryWatch(null), isNull);
    (await client.get('/telescope/requests')).expectStatus(404);
    (await client.get('/ping')).expectStatus(200);
    Telescope.record(const PingEntry());
    Telescope.dump('x');
    await Telescope.flush();
  });

  test('off is the default outside the local environments', () {
    // the tests run with no APP_ENV
    expect(TelescopeConfig.isLocal, isFalse);
    expect(TelescopeConfig().enabled, isFalse);
    expect(TelescopeConfig().filter, isNotNull);
  });

  test(
    'the dashboard refuses access with no authorize outside local',
    () async {
      await remakeTables('telescope');
      DoxTestClient client = await DoxTestClient.start(
        app(TelescopeConfig(enabled: true, connection: 'telescope')),
      );
      addTearDown(client.close);
      (await client.get('/telescope/requests')).expectStatus(403);
      (await client.get('/telescope/monitoring')).expectStatus(403);
      TestResponse theme = await client.get('/telescope/theme/dark');
      theme.expectStatus(403);
      expect(theme.header('set-cookie'), isNull);
    },
  );

  test('authorize decides', () async {
    await remakeTables('telescope');
    DoxTestClient client = await DoxTestClient.start(
      app(
        TelescopeConfig(
          enabled: true,
          connection: 'telescope',
          authorize: (DoxRequest req) => req.header('x-admin') == '1',
        ),
      ),
    );
    addTearDown(client.close);
    (await client.get('/telescope/requests')).expectStatus(403);
    (await client.get(
      '/telescope/requests',
      headers: <String, String>{'x-admin': '1'},
    )).expectStatus(200);
  });

  test('a failing write never breaks the request', () async {
    Schema schema = Schema(SqlQueryBuilder().getDBDriver('telescope'));
    await TelescopeTables.down(schema);
    DoxTestClient client = await DoxTestClient.start(
      app(testConfig('telescope')),
    );
    addTearDown(client.close);
    for (int i = 0; i < 3; i++) {
      (await client.get('/ping')).expectStatus(200).expectBody('pong');
    }
    await Telescope.flush();
  });

  test('the production filter keeps only problems, monitored tags win', () {
    Recorder recorder = Recorder(
      TelescopeConfig(filter: TelescopeConfig.onlyProblems),
      TelescopeStore('telescope'),
    );
    IncomingEntry ok = IncomingEntry(
      EntryType.request,
      <String, Object?>{},
      tags: <String>['status:200', 'Auth:7'],
    );
    IncomingEntry bad = IncomingEntry(
      EntryType.request,
      <String, Object?>{},
      tags: <String>['status:503'],
    );
    IncomingEntry slow = IncomingEntry(
      EntryType.query,
      <String, Object?>{},
      tags: <String>['slow'],
    );
    IncomingEntry error = IncomingEntry(
      EntryType.exception,
      <String, Object?>{},
    );
    expect(
      <IncomingEntry>[ok, bad, slow, error].where(recorder.passes),
      <IncomingEntry>[bad, slow, error],
    );
    recorder.monitored = <String>{'Auth:7'};
    expect(recorder.passes(ok), isTrue);
  });

  test('custom tags', () {
    Recorder recorder = Recorder(
      testConfig(
        'telescope',
        tag: (IncomingEntry e) => <String>['type:${e.type.slug}'],
      ),
      TelescopeStore('telescope'),
    );
    IncomingEntry a1 = IncomingEntry(
      EntryType.query,
      <String, Object?>{},
      batchId: 'a',
    );
    recorder.tag(a1);
    recorder.tag(a1);
    expect(a1.tags, <String>['type:queries']);
  });

  test('content that the driver gives decoded (MariaDB) is kept', () {
    StoredEntry entry = StoredEntry(<String, dynamic>{
      'sequence': 1,
      'type': 'requests',
      'content': <String, dynamic>{'uri': '/a'},
    });
    expect(entry.content, <String, Object?>{'uri': '/a'});
  });

  for (String c in connections) {
    group('$c |', () {
      setUp(() => remakeTables(c));

      test('prune by age and by count, with the tags', () async {
        TelescopeStore store = TelescopeStore(c);
        DateTime now = DateTime.now().toUtc();
        await store.insert(<IncomingEntry>[
          for (int i = 0; i < 5; i++)
            IncomingEntry(
              EntryType.log,
              <String, Object?>{'i': i},
              tags: <String>['old'],
              batchId: 'x',
              createdAt: now.subtract(const Duration(hours: 30)),
            ),
          for (int i = 0; i < 5; i++)
            IncomingEntry(
              EntryType.log,
              <String, Object?>{'i': i},
              tags: <String>['new'],
              batchId: 'y',
              createdAt: now,
            ),
        ]);
        Recorder recorder = Recorder(
          TelescopeConfig(connection: c, maxEntries: 3),
          store,
        );
        await recorder.prune();
        List<StoredEntry> left = await store.list(EntryType.log);
        expect(left, hasLength(3));
        expect(left.map((StoredEntry e) => e.content['i']), <int>[4, 3, 2]);
        expect(await store.list(EntryType.log, tag: 'old'), isEmpty);
        DBDriver db = SqlQueryBuilder().getDBDriver(c);
        List<Map<String, dynamic>> tags = await db.query(
          'SELECT COUNT(*) AS n FROM telescope_entries_tags',
        );
        expect(int.parse('${tags.first['n']}'), 3);
      });

      test('entries keep their JSON and time', () async {
        TelescopeStore store = TelescopeStore(c);
        IncomingEntry e = IncomingEntry(EntryType.query, <String, Object?>{
          'sql': "SELECT '<b>' -- ünï",
          'n': 1.5,
          'list': <Object?>[1, null, true],
        }, familyHash: hashText('x'));
        await store.insert(<IncomingEntry>[e]);
        StoredEntry s = (await store.find(e.uuid))!;
        expect(s.content, e.content);
        expect(s.familyHash, e.familyHash);
        expect(s.type, EntryType.query);
        expect(
          s.createdAt!.difference(e.createdAt).inSeconds.abs(),
          lessThan(2),
        );
      });
    });
  }

  test('the shaper hides fields at any depth and cuts long text', () {
    Shaper shaper = Shaper(
      hiddenFields: <String>{'password'},
      maxValueBytes: 30,
      maxEntryBytes: 64 * 1024,
    );
    expect(
      shaper.shape(<String, Object?>{
        'list': <Object>[
          <String, String>{
            'PASSWORD': 'x',
            'name': 'abcdefghijklmnopqrstuvwxyz0123456789',
          },
        ],
      }),
      <String, Object>{
        'list': <Object>[
          <String, String>{
            'PASSWORD': '********',
            'name': 'abcdefghijkl... (24 more bytes)',
          },
        ],
      },
    );
    // UTF-8 bytes, not characters
    expect(Shaper.utf8Length('ü😀'), 6);
    expect(Shaper.cutBytes('😀' * 100, 40), startsWith('😀'));
    expect(Shaper.utf8Length(Shaper.cutBytes('😀' * 100, 40)), lessThan(48));
  });

  test('the whole entry is bounded in bytes', () {
    Shaper shaper = Shaper(
      hiddenFields: <String>{},
      maxValueBytes: 16 * 1024,
      maxEntryBytes: 64 * 1024,
    );
    Map<String, Object?> big = <String, Object?>{
      'payload': <String, String>{for (int i = 0; i < 50000; i++) 'k$i': 'v'},
      'deep': <Object?>[for (int i = 0; i < 100; i++) 'ü' * 2000],
    };
    String json = jsonEncode(shaper.shape(big));
    expect(Shaper.utf8Length(json), lessThanOrEqualTo(64 * 1024));
    expect(json, contains('more fields'));
  });

  test('texts with many escapes are cut, and the short fields stay', () {
    Shaper shaper = Shaper(
      hiddenFields: <String>{},
      maxValueBytes: 16 * 1024,
      maxEntryBytes: 64 * 1024,
    );
    for (String part in <String>['"', r'\', '\n', '\x01', '{"a":"ü😀"}']) {
      Map<String, Object?> out = shaper.shape(<String, Object?>{
        'sql': 'insert into t',
        'time': 5,
        'slow': true,
        'bindings': <String, Object?>{
          for (int i = 0; i < 100; i++) 'p$i': part * (16000 ~/ part.length),
        },
      });
      expect(out['sql'], 'insert into t', reason: part);
      expect(out['slow'], true, reason: part);
      expect(out.containsKey('preview'), isFalse, reason: part);
      expect(shaper.truncated, isTrue);
      expect(Shaper.utf8Length(shaper.json), lessThanOrEqualTo(64 * 1024));
      // the entry is still well filled
      expect(Shaper.utf8Length(shaper.json), greaterThan(48 * 1024));
    }
    String text = 'a"\\\n\x01\b\x0Bü😀';
    expect(Shaper.jsonLength(text), Shaper.utf8Length(jsonEncode(text)) - 2);
  });

  group('startup notice', () {
    test('the address uses the server and the path of the config', () {
      StartupNotice n = StartupNotice(
        TelescopeConfig(
          enabled: true,
          path: 'tools/scope/',
          authorize: allowAll,
        ),
      );
      expect(
        n.text('http://127.0.0.1:4555'),
        'Telescope: http://127.0.0.1:4555/tools/scope',
      );
      expect(
        StartupNotice(TelescopeConfig(enabled: true, authorize: allowAll))
            .text('https://[::1]:8443'),
        'Telescope: https://[::1]:8443/telescope',
      );
    });

    test('an address that listens everywhere opens at 127.0.0.1', () {
      Map<String, String> cases = <String, String>{
        'http://[::]:3197': 'http://127.0.0.1:3197',
        'http://0.0.0.0:3000': 'http://127.0.0.1:3000',
        'https://[::]:8443': 'https://127.0.0.1:8443',
        'http://127.0.0.1:3000': 'http://127.0.0.1:3000',
        'http://localhost:3000': 'http://localhost:3000',
        'http://[::1]:3000': 'http://[::1]:3000',
        'http://192.168.1.20:3000': 'http://192.168.1.20:3000',
        'https://10.0.0.5:443': 'https://10.0.0.5:443',
      };
      cases.forEach((String from, String to) {
        expect(StartupNotice.openable(from), to, reason: from);
      });
      expect(
        StartupNotice(TelescopeConfig(enabled: true, authorize: allowAll))
            .text('http://[::]:3197'),
        'Telescope: http://127.0.0.1:3197/telescope',
      );
    });

    test('outside the local environments with no authorize: a hint', () {
      expect(TelescopeConfig.isLocal, isFalse);
      expect(
        StartupNotice(TelescopeConfig(enabled: true)).text('http://h:1'),
        'Telescope is on, but the dashboard needs TelescopeConfig.authorize '
        'in this environment: http://h:1/telescope',
      );
    });

    test('the line comes from the server hook, once; not without it', () async {
      await remakeTables('telescope');
      List<String> lines = <String>[];
      void spy(LogEvent e) {
        if ('${e.message}'.startsWith('Telescope')) lines.add('${e.message}');
      }

      Logger.listen(spy);
      addTearDown(() => Logger.removeListener(spy));
      // a test client starts the providers but no server: no line
      DoxTestClient client = await DoxTestClient.start(
        app(
          TelescopeConfig(
            enabled: true,
            connection: 'telescope',
            authorize: allowAll,
          ),
        ),
      );
      addTearDown(client.close);
      expect(lines, isEmpty);
      // the hook of dox_core gives the address of the server
      StartupNotice(TelescopeConfig(enabled: true, authorize: allowAll))
          .started(Uri.parse('http://[::]:4100'));
      expect(lines, <String>['Telescope: http://127.0.0.1:4100/telescope']);
    });

    test('a second start of the providers adds no second callback', () async {
      bool web = Dox().isWebServer;
      addTearDown(() => Dox().isWebServer = web);
      Dox().isWebServer = true;
      int before = StartupNotice.registrations;
      TelescopeConfig on = TelescopeConfig(enabled: true, authorize: allowAll);
      expect(StartupNotice(on).listen(), isTrue);
      expect(StartupNotice(on).listen(), isTrue);
      expect(StartupNotice.registrations, before == 0 ? 1 : before);
      expect(StartupNotice.registrations, lessThanOrEqualTo(1));
      // the callback writes for the Telescope that runs, nothing when off
      List<String> lines = <String>[];
      void spy(LogEvent e) {
        if ('${e.message}'.startsWith('Telescope')) lines.add('${e.message}');
      }

      Logger.listen(spy);
      addTearDown(() => Logger.removeListener(spy));
      await Telescope.stop();
      StartupNotice.onStarted(Uri.parse('http://[::]:4100'));
      expect(lines, isEmpty);
    });

    test('off, or no web server: it does not listen', () {
      bool web = Dox().isWebServer;
      addTearDown(() => Dox().isWebServer = web);
      Dox().isWebServer = true;
      expect(StartupNotice(TelescopeConfig(enabled: false)).listen(), isFalse);
      Dox().isWebServer = false;
      expect(StartupNotice(TelescopeConfig(enabled: true)).listen(), isFalse);
    });
  });

  test('review 12: a cut entry is searched by what it shows', () {
    Shaper shaper = Shaper(
      hiddenFields: const <String>{},
      maxValueBytes: 64 * 1024,
      maxEntryBytes: 64 * 1024,
    );
    shaper.shape(<String, Object?>{'a': '\x01' * 12000, 'b': 'uniqueword'});
    expect(shaper.truncated, isTrue);
    // the search text holds a word only when the stored JSON has it
    for (String word in <String>['uniqueword', 'more bytes']) {
      expect(
        shaper.searchText.contains(word),
        shaper.json.contains(word),
        reason: word,
      );
    }
    shaper.shape(<String, Object?>{
      'a': <String>[for (int i = 0; i < 9; i++) '\x01' * 12000],
      'b': 'uniqueword',
    });
    expect(shaper.json, contains('more fields'));
    expect(shaper.json, isNot(contains('uniqueword')));
    expect(shaper.searchText, isNot(contains('uniqueword')));
  });

  test('review 12: back and from never leave the dashboard, also at /', () {
    for (String base in <String>['', '/telescope']) {
      for (String bad in <String>[
        '$base/\\/evil.com',
        '$base/\\evil.com',
        '//evil.com',
        '$base/\t/evil.com',
        // `%5c` as the dashboard reads it: decoded
        '$base/${Uri.decodeComponent('%5c')}/evil.com',
      ]) {
        String to = TelescopeDashboard.safeLocal(bad, base, 'fallback');
        expect(
          to == 'fallback' || !to.contains('evil'),
          isTrue,
          reason: '$base $bad',
        );
      }
      expect(
        TelescopeDashboard.safeLocal('$base/requests?q=a', base, 'fallback'),
        '$base/requests?q=a',
      );
    }
    expect(TelescopeDashboard.safeLocal('/\\/evil.com', '', 'f'), 'f');
    expect(TelescopeDashboard.safeLocal('//evil', '', 'f'), 'f');
  });
}
