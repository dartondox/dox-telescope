import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/router/route_data.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/recorder.dart';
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

AppConfig app(TelescopeConfig config) => AppConfig(
  appKey: 'k' * 32,
  routers: <Router>[PingRouter()],
  providers: <DoxProvider>[TelescopeProvider(config)],
);

void main() {
  setUpAll(() {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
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
    Telescope.record(EntryType.request, <String, Object?>{'a': 1});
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
      recorder.keep(<IncomingEntry>[ok, bad, slow, error]),
      <IncomingEntry>[bad, slow, error],
    );
    recorder.monitored = <String>{'Auth:7'};
    expect(recorder.keep(<IncomingEntry>[ok]), <IncomingEntry>[ok]);
  });

  test('batch filter and custom tags', () {
    Recorder recorder = Recorder(
      testConfig(
        'telescope',
        filterBatch: (List<IncomingEntry> batch) =>
            batch.any((IncomingEntry e) => e.type == EntryType.exception),
        tag: (IncomingEntry e) => <String>['type:${e.type.slug}'],
      ),
      TelescopeStore('telescope'),
    );
    IncomingEntry a1 = IncomingEntry(
      EntryType.query,
      <String, Object?>{},
      batchId: 'a',
    );
    IncomingEntry a2 = IncomingEntry(
      EntryType.exception,
      <String, Object?>{},
      batchId: 'a',
    );
    IncomingEntry b1 = IncomingEntry(
      EntryType.query,
      <String, Object?>{},
      batchId: 'b',
    );
    expect(recorder.keep(<IncomingEntry>[a1, b1, a2]), <IncomingEntry>[a1, a2]);
    expect(a1.tags, contains('type:queries'));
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
        }, familyHash: IncomingEntry.hash('x'));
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

  test('safe() hides fields at any depth and cuts long text', () {
    Telescope.start(testConfig('telescope', maxContentBytes: 10));
    expect(
      Telescope.safe(<String, Object>{
        'list': <Object>[
          <String, String>{'PASSWORD': 'x', 'name': 'abcdefghijklmnop'},
        ],
      }),
      <String, Object>{
        'list': <Object>[
          <String, String>{
            'PASSWORD': '********',
            'name': 'abcdefghij... (6 more)',
          },
        ],
      },
    );
    expect(
      Telescope.hideHeaders(<String, Object?>{'Set-Cookie': 'a', 'x': 'b'}),
      <String, Object?>{'Set-Cookie': '********', 'x': 'b'},
    );
  });
}
