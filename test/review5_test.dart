import 'dart:convert';
import 'dart:io';

import 'package:dox_cache/dox_cache.dart' show CacheStore, MemoryDriver;
import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/router/route_data.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_scheduler/dox_scheduler.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/entry.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/telescope.dart'
    show currentRecorder, startTelescopeWith;
import 'package:test/test.dart';

import 'support.dart';

class NullStore extends TelescopeStore {
  NullStore() : super(null);

  List<IncomingEntry> written = <IncomingEntry>[];

  @override
  Future<void> insert(List<IncomingEntry> entries) async =>
      written.addAll(entries);

  @override
  Future<(bool, Set<String>)> state() async => (false, <String>{});
}

class PathRouter extends Router {
  @override
  void register() {
    Route.get('api/hook', (DoxRequest req) => 'hook');
    Route.get('apix', (DoxRequest req) => 'apix');
    Route.get('page', (DoxRequest req) => 'page');
    Route.get(
      'go',
      (DoxRequest req) => redirect('/cb?token=SECRET2#access_token=SECRET3'),
    );
  }
}

Future<String> raw(int port, String target, {String extra = ''}) async {
  Socket s = await Socket.connect('127.0.0.1', port);
  s.write(
    'GET $target HTTP/1.1\r\nHost: 127.0.0.1:$port\r\n$extra'
    'Connection: close\r\n\r\n',
  );
  String out = await utf8.decoder.bind(s).join();
  s.destroy();
  return out.split('\r\n').first;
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

  test('A1: big raw content counts; the cap holds', () async {
    NullStore store = NullStore();
    startTelescopeWith(
      TelescopeConfig(
        enabled: true,
        watchers: <Watcher>[DumpWatcher()],
        filter: keepAll,
        filterBatch: (List<IncomingEntry> b) => true,
      ),
      store,
    );
    String big = 'x' * (2 * 1024 * 1024);
    String mid = 'y' * (100 * 1024);
    int cap = Telescope.config!.maxBufferBytes;
    // one raw value of 100 K characters counts as at least its 200 KB
    Telescope.runInBatch(
      () => Telescope.dump(<String, Object?>{'html': mid}),
      batchId: 'one',
    );
    expect(currentRecorder()!.bytes, greaterThanOrEqualTo(2 * mid.length));
    Telescope.endBatch('one');
    await Telescope.flush();
    store.written.clear();
    int most = 0;
    Telescope.runInBatch(() {
      for (int i = 0; i < 100; i++) {
        // over the raw limit: only the cut form stays
        Telescope.dump(<String, Object?>{'html': '$i$big'});
        // under it: the raw content stays and counts as it is
        Telescope.dump(<String, Object?>{'html': '$i$mid'});
        int bytes = currentRecorder()!.bytes;
        if (bytes > most) most = bytes;
      }
    }, batchId: 'job1');
    // 100 kept raw values of 200 KB (UTF-16) are 20 MB: over the 16 MB
    // cap, so parts were decided early
    expect(most, lessThanOrEqualTo(cap));
    expect(most, greaterThan(cap ~/ 2));
    Telescope.endBatch('job1');
    await Telescope.flush();
    // the search text of each entry (up to 32 KB) counts too: with the
    // cap held, the buffer can be full, and then a few entries are
    // dropped (with a warning) instead of going over the cap
    expect(store.written.length, inInclusiveRange(150, 200));
    // the oversized ones keep no raw content
    for (IncomingEntry e in store.written) {
      expect(stateOf(e).rawSize, 0);
    }
  });

  test('A2/A3: URLs in headers, and paths with //', () async {
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[PathRouter()],
        providers: <DoxProvider>[
          TelescopeProvider(
            TelescopeConfig(
              enabled: true,
              connection: c,
              authorize: allowAll,
              filter: keepAll,
              ignorePaths: <String>['/api/hook'],
              flushInterval: const Duration(milliseconds: 5),
            ),
          ),
        ],
      ),
    );
    addTearDown(client.close);
    await TelescopeStore(c).clear();
    int port = client.baseUri.port;
    expect(await raw(port, '/api//hook'), contains('200'));
    // the router serves these as the dashboard: not recorded
    for (String target in <String>[
      '/telescope//requests',
      '/./telescope/requests',
      '/x/../telescope/requests',
      '/%74elescope/requests',
    ]) {
      expect(await raw(port, target), contains('200'), reason: target);
    }
    await raw(
      port,
      '/page',
      extra: 'Referer: http://127.0.0.1/reset?token=SECRET1&a=1\r\n',
    );
    await raw(port, '/go');
    List<StoredEntry> requests = await stored(c, EntryType.request);
    expect(requests.map((StoredEntry e) => e.content['uri']), <String>[
      '/page',
      '/go',
    ]);
    String all = jsonEncode(<Object?>[
      for (StoredEntry e in requests) e.content,
    ]);
    for (String secret in <String>['SECRET1', 'SECRET2', 'SECRET3']) {
      expect(all, isNot(contains(secret)), reason: secret);
    }
    Map<dynamic, dynamic> headers =
        requests.first.content['headers'] as Map<dynamic, dynamic>;
    expect(headers['referer'], 'http://127.0.0.1/reset?token=********&a=1');
    Map<dynamic, dynamic> answer =
        requests.last.content['response_headers'] as Map<dynamic, dynamic>;
    expect(answer['location'], '/cb?token=********');
  });

  test('A3: a dashboard under a longer path, asked with //', () async {
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[PathRouter()],
        providers: <DoxProvider>[
          TelescopeProvider(
            TelescopeConfig(
              enabled: true,
              connection: c,
              path: '/admin/telescope',
              authorize: allowAll,
              filter: keepAll,
              flushInterval: const Duration(milliseconds: 5),
            ),
          ),
        ],
      ),
    );
    addTearDown(client.close);
    await TelescopeStore(c).clear();
    int port = client.baseUri.port;
    expect(await raw(port, '/admin//telescope/requests'), contains('200'));
    await raw(port, '/page');
    List<StoredEntry> requests = await stored(c, EntryType.request);
    expect(requests.map((StoredEntry e) => e.content['uri']), <String>[
      '/page',
    ]);
  });

  test('A4: a skipped run leaves no entry', () async {
    NullStore store = NullStore();
    startTelescopeWith(
      testConfig(c, watchers: <Watcher>[ScheduleWatcher(), DumpWatcher()]),
      store,
    );
    Schedule s = Schedule();
    // the filter runs inside the run, like the lock of onOneServer
    s.call('never', () {}).when(() {
      Telescope.dump('the filter ran');
      return false;
    });
    Scheduler scheduler = Scheduler(
      tasks: s.tasks,
      store: CacheStore(MemoryDriver()),
      out: StringBuffer(),
      err: StringBuffer(),
    );
    expect(
      await scheduler.runTask(s.tasks.single, DateTime.now()),
      TaskOutcome.skipped,
    );
    await Telescope.flush();
    expect(store.written, isEmpty);
    expect(currentRecorder()!.bytes, 0);
  });

  test('A5: Sec-Fetch-Site same-origin is enough behind a proxy', () async {
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[PathRouter()],
        providers: <DoxProvider>[
          TelescopeProvider(
            TelescopeConfig(enabled: true, connection: c, authorize: allowAll),
          ),
        ],
      ),
    );
    addTearDown(client.close);
    Map<String, String> form = <String, String>{
      'Content-Type': 'application/x-www-form-urlencoded',
    };
    // the proxy changed Host: Origin does not match
    Map<String, String> proxied = <String, String>{
      ...form,
      'Origin': 'https://app.example.com',
    };
    (await client.post(
      '/telescope/monitoring',
      body: 'tag=x',
      headers: proxied,
    )).expectStatus(403);
    (await client.post(
      '/telescope/monitoring',
      body: 'tag=x',
      headers: <String, String>{...proxied, 'Sec-Fetch-Site': 'same-origin'},
    )).expectStatus(303);
    (await client.post(
      '/telescope/monitoring',
      body: 'tag=x',
      headers: <String, String>{...proxied, 'Sec-Fetch-Site': 'cross-site'},
    )).expectStatus(403);
    (await client.post(
      '/telescope/monitoring',
      body: 'tag=x',
      headers: form,
    )).expectStatus(403);
    await TelescopeStore(c).unmonitor('x');
  });

  test('A5 (r6): an ignored prefix is a whole path part', () async {
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[PathRouter()],
        providers: <DoxProvider>[
          TelescopeProvider(
            TelescopeConfig(
              enabled: true,
              connection: c,
              authorize: allowAll,
              filter: keepAll,
              ignorePaths: <String>['/api'],
              flushInterval: const Duration(milliseconds: 5),
            ),
          ),
        ],
      ),
    );
    addTearDown(client.close);
    await TelescopeStore(c).clear();
    int port = client.baseUri.port;
    expect(await raw(port, '/api/hook'), contains('200'));
    expect(await raw(port, '/apix'), contains('200'));
    List<StoredEntry> requests = await stored(c, EntryType.request);
    expect(requests.map((StoredEntry e) => e.content['uri']), <String>[
      '/apix',
    ]);
  });
}
