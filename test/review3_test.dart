import 'dart:async';
import 'dart:io';

import 'package:dox_auth/dox_auth.dart' show Gate;
import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/router/route_data.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/entry.dart';
import 'package:dox_telescope/src/recorder.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/telescope.dart'
    show maskUri, startTelescopeWith;
import 'package:ioredis/ioredis.dart';
import 'package:test/test.dart';

import 'support.dart';

/// keeps the written entries in memory
class MemStore extends TelescopeStore {
  MemStore({this.stateDelay = Duration.zero, this.paused = false})
    : super('telescope');

  final Duration stateDelay;
  bool paused;
  Set<String> tags = <String>{};
  List<IncomingEntry> written = <IncomingEntry>[];

  @override
  Future<void> insert(List<IncomingEntry> entries) async =>
      written.addAll(entries);

  @override
  Future<(bool, Set<String>)> state() async {
    bool p = paused;
    Set<String> t = tags;
    await Future<void>.delayed(stateDelay);
    return (p, t);
  }
}

IncomingEntry sized(String batch, int size) {
  IncomingEntry e = IncomingEntry(EntryType.log, <String, Object?>{
    'm': 'x',
  }, batchId: batch);
  stateOf(e)
    ..json = '{}'
    ..size = size;
  return e;
}

/// the README example
class PaymentEntry extends TelescopeEntry {
  PaymentEntry(this.orderId, this.cents);

  final int orderId;
  final int cents;

  @override
  EntryType get type => EntryType.event;

  @override
  List<String> get tags => <String>['order:$orderId'];

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'summary': 'payment $orderId',
    'cents': cents,
  };
}

/// a model with its own JSON
class Pet extends Model<Pet> {
  @override
  String get tableName => 'pets';

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'name': 'rex',
    'password': 'PETPW',
  };
}

class ModelRouter extends Router {
  @override
  void register() {
    Route.get('pet', (DoxRequest req) => Pet());
    Route.get('pets', (DoxRequest req) => <Pet>[Pet(), Pet()]);
    Route.get('quick', (DoxRequest req) => 'quick');
  }
}

void main() {
  String c = testConnection;

  setUpAll(() async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    Dox().isWebServer = true;
    await remakeTables(c);
  });

  tearDown(() async {
    await Telescope.stop();
    Route().setRoutes(<RouteData>[]);
    Dox().doxProviders.clear();
  });

  test('A1: a full buffer releases the oldest open batch', () async {
    MemStore store = MemStore();
    Recorder r = Recorder(
      TelescopeConfig(
        filter: keepAll,
        filterBatch: (List<IncomingEntry> es) => true,
        maxBufferBytes: 1000,
        flushInterval: const Duration(milliseconds: 5),
      ),
      store,
    );
    r.openBatch('long');
    for (int i = 0; i < 10; i++) {
      r.add(sized('long', 100));
    }
    r.add(sized('other', 100));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(r.dropped, 0);
    expect(store.written, hasLength(11));
    r.cancel();
  });

  test('A2: the batch filter sees the tags of the tagger', () async {
    MemStore store = MemStore();
    List<List<String>> seen = <List<String>>[];
    startTelescopeWith(
      TelescopeConfig(
        enabled: true,
        filter: keepAll,
        tag: (IncomingEntry e) => <String>['vip'],
        filterBatch: (List<IncomingEntry> es) {
          seen.addAll(es.map((IncomingEntry e) => List<String>.of(e.tags)));
          return es.any((IncomingEntry e) => e.tags.contains('vip'));
        },
        flushInterval: const Duration(milliseconds: 5),
      ),
      store,
    );
    Telescope.runInBatch(() => Telescope.dump('hello'), batchId: 'b1');
    Telescope.endBatch('b1');
    await Telescope.flush();
    expect(seen, <List<String>>[
      <String>['vip'],
    ]);
    expect(store.written, hasLength(1));
    // tagged once
    expect(store.written.single.tags, <String>['vip']);
  });

  test(
    'A3: the README example stores an event with the default watchers',
    () async {
      await TelescopeStore(c).clear();
      Telescope.start(testConfig(c));
      expect(Telescope.watches(EntryType.event), isTrue);
      Telescope.runInBatch(() => Telescope.record(PaymentEntry(12, 1200)));
      List<StoredEntry> events = await stored(c, EntryType.event);
      expect(events.single.startUs, isA<int>());
      expect(withoutTimes(events.single.content), <String, Object?>{
        'summary': 'payment 12',
        'cents': 1200,
      });
      expect(await TelescopeStore(c).tagsOf(events.single.uuid), <String>[
        'order:12',
      ]);
    },
  );

  test('A4: the inner functions are not public', () async {
    File probe = File('test/_export_probe.dart');
    probe.writeAsStringSync('''
import 'package:dox_telescope/dox_telescope.dart';

void main() {
  print(recordContent);
  print(currentRecorder);
  print(maskUri);
  print(hideHeaders);
  print(hiddenKey);
  print(TelescopeStore);
  print(StoredEntry);
  print(EntryState);
  print(TelescopeMiddleware);
  print(TelescopeDashboard);
  print(recordException);
  print(redisShown);
}
''');
    addTearDown(probe.deleteSync);
    ProcessResult result = await Process.run('dart', <String>[
      'analyze',
      probe.path,
    ]);
    String out = '${result.stdout}';
    for (String name in <String>[
      'recordContent',
      'currentRecorder',
      'maskUri',
      'hideHeaders',
      'hiddenKey',
      'TelescopeStore',
      'StoredEntry',
      'EntryState',
      'TelescopeMiddleware',
      'TelescopeDashboard',
      'recordException',
      'redisShown',
    ]) {
      expect(out, contains("Undefined name '$name'"), reason: name);
    }
  });

  test('A5: a hook wrapped by another tool is not recorded twice after a '
      'restart', () async {
    MemStore store = MemStore();
    TelescopeConfig config() => TelescopeConfig(
      enabled: true,
      filter: keepAll,
      watchers: <Watcher>[RedisWatcher()],
      flushInterval: const Duration(milliseconds: 5),
    );
    RedisConnection.commandListener = null;
    startTelescopeWith(config(), store);
    RedisCommandListener? inner = RedisConnection.commandListener;
    RedisConnection.commandListener = (List<Object> c, Duration d) =>
        inner?.call(c, d);
    await Telescope.stop();
    startTelescopeWith(config(), store);
    Telescope.runInBatch(
      () =>
          RedisConnection.commandListener!(<Object>['GET', 'k'], Duration.zero),
      batchId: 'b',
    );
    await Telescope.flush();
    expect(store.written, hasLength(1));
    // stopped: the wrapper stays, but records nothing
    await Telescope.stop();
    RedisConnection.commandListener!(<Object>['GET', 'k'], Duration.zero);
    expect(store.written, hasLength(1));
    RedisConnection.commandListener = null;
  });

  test(
    'A6: the gate hook is there once, also after starts and a flush',
    () async {
      MemStore store = MemStore();
      startTelescopeWith(
        testConfig(c, watchers: <Watcher>[GateWatcher(), JobWatcher()]),
        store,
      );
      GateWatcher gate = GateWatcher()
        ..start()
        ..start();
      await Telescope.runInBatch(() => Gate.allows(null, 'a'), batchId: 'g1');
      await Telescope.flush();
      expect(store.written, hasLength(1));
      Gate.flush();
      gate.start();
      await Telescope.runInBatch(() => Gate.allows(null, 'b'), batchId: 'g2');
      await Telescope.flush();
      expect(store.written, hasLength(2));
    },
  );

  test('A7: no write after the pools closed; no timer after stop', () async {
    MemStore store = MemStore();
    startTelescopeWith(testConfig(c), store);
    Telescope.runInBatch(() => Telescope.dump('before'), batchId: 'a');
    await SqlQueryBuilder.close();
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    Telescope.runInBatch(() => Telescope.dump('after'), batchId: 'b');
    // a flush would write it if the recorder still wrote
    await Telescope.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      store.written.map((IncomingEntry e) => jsonWithoutTimes(stateOf(e).json)),
      <String>['{"dump":"before"}'],
    );
    await remakeTables(c);
  });

  test('A8: stop() waits for the record of the last request', () async {
    await TelescopeStore(c).clear();
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[ModelRouter()],
        providers: <DoxProvider>[TelescopeProvider(testConfig(c))],
      ),
    );
    addTearDown(client.close);
    // stop at once: the record waits for a zero delay timer
    Future<TestResponse> answer = client.get('/quick');
    TestResponse res = await answer;
    res.expectStatus(200);
    await Telescope.stop();
    List<StoredEntry> requests = await TelescopeStore(c)
        .list(EntryType.request);
    expect(requests.map((StoredEntry e) => e.content['uri']), <String>[
      '/quick',
    ]);
  });

  test(
    'A9: an entry counts its memory, and drops its map when it can',
    () async {
      MemStore store = MemStore();
      startTelescopeWith(testConfig(c), store);
      // the first entry reads the state; the second is decided at once
      Telescope.runInBatch(() => Telescope.dump('a'), batchId: 'x');
      await Telescope.flush();
      IncomingEntry? last;
      Telescope.runInBatch(() => Telescope.dump('b'), batchId: 'y');
      await Telescope.flush();
      last = store.written.last;
      expect(stateOf(last).size, greaterThanOrEqualTo(entryOverheadForTest));
      expect(last.content, isEmpty);
      expect(stateOf(last).json, '{"dump":"b"}');
    },
  );

  test('L6: the search text counts in the memory of an entry', () async {
    MemStore store = MemStore();
    startTelescopeWith(testConfig(c), store);
    Telescope.runInBatch(() => Telescope.dump('a'), batchId: 'x');
    await Telescope.flush();
    Telescope.runInBatch(() => Telescope.dump('z' * 8000), batchId: 'y');
    await Telescope.flush();
    IncomingEntry last = store.written.last;
    String search = stateOf(last).searchText!;
    expect(search.length, greaterThan(7000));
    expect(
      stateOf(last).size,
      greaterThanOrEqualTo(
        entryOverheadForTest +
            2 * stateOf(last).json!.length +
            2 * search.length,
      ),
    );
  });

  test(
    'A10: a state read that started before a dashboard change is ignored',
    () async {
      MemStore store = MemStore(stateDelay: const Duration(milliseconds: 100));
      Recorder r = Recorder(testConfig(c), store);
      r.add(sized('x', 10)); // starts a read: paused = false
      r.noteState(paused: true);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(r.paused, isTrue);
      r.cancel();
    },
  );

  test('A11: a model (and a list of models) is stored as its JSON', () async {
    await TelescopeStore(c).clear();
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[ModelRouter()],
        providers: <DoxProvider>[TelescopeProvider(testConfig(c))],
      ),
    );
    addTearDown(client.close);
    (await client.get('/pet')).expectStatus(200);
    (await client.get('/pets')).expectStatus(200);
    Telescope.runInBatch(() => Telescope.dump(Pet()), batchId: 'd');
    List<StoredEntry> requests = await stored(c, EntryType.request);
    expect(requests.first.content['response'], <String, Object?>{
      'name': 'rex',
      'password': '********',
    });
    expect(requests.last.content['response'], hasLength(2));
    expect(
      (await stored(c, EntryType.dump)).single.content['dump'],
      <String, Object?>{'name': 'rex', 'password': '********'},
    );
  });

  test('A12: the fragment of a URL is not stored', () {
    Telescope.start(testConfig(c, watchers: <Watcher>[]));
    expect(
      maskUri(Uri.parse('https://u:p@x.com/cb?a=1#access_token=SECRET')),
      'https://x.com/cb?a=1',
    );
  });

  test('A14: a second recorder reads pause and monitored tags from the '
      'table', () async {
    TelescopeStore table = TelescopeStore(c);
    Recorder other = Recorder(
      testConfig(c, filter: TelescopeConfig.onlyProblems),
      table,
    );
    await table.setPaused(true);
    await table.monitor('vip');
    // a first entry starts the read; the write waits for it
    other.add(sized('x', 10));
    await other.flush();
    expect(other.paused, isTrue);
    expect(other.monitored, contains('vip'));
    await table.setPaused(false);
    await table.unmonitor('vip');
    other.cancel();
  });
}

/// the overhead of each entry, see `entryOverhead`
const int entryOverheadForTest = 512;
