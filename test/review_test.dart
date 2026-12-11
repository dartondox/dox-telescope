import 'dart:convert';
import 'dart:io';

import 'package:dox_cache/dox_cache.dart';
import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_inertia/dox_inertia.dart' show Inertia;
import 'package:dox_mailer/dox_mailer.dart'
    show Address, ArrayTransport, Mail, MailConfig, Message, Transport;
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_scheduler/dox_scheduler.dart';
import 'package:dox_auth/dox_auth.dart' show Gate;
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/entry.dart';
import 'package:dox_telescope/src/watchers/package_watchers.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/recorder.dart';
import 'package:test/test.dart';

import 'support.dart';

late Uri echo;

class ReviewRouter extends Router {
  @override
  void register() {
    Route.get('json-text', jsonText);
    Route.get('session', session);
    Route.get('client', client);
    Route.get('mail', mail);
  }

  /// a JSON body as a String, with a secret
  String jsonText(DoxRequest req) =>
      jsonEncode(<String, String>{'token': 'T0K3N', 'name': 'ann'});

  /// what the cache session driver does
  Future<String> session(DoxRequest req) async {
    CacheStore cache = CacheStore(MemoryDriver());
    await cache.put('session:SID123', <String, String>{'user': '1'});
    await cache.get('session:SID123');
    await cache.put('rate_limit:api:1.2.3.4:1', 3);
    return 'ok';
  }

  Future<String> client(DoxRequest req) async {
    DoxHttpClient http = DoxHttpClient();
    await http.get(
      echo.resolve('/x?token=SECRET9&page=2'),
      headers: <String, String>{'Authorization': 'Bearer SECRET8', 'x-a': 'a'},
    );
    http.close();
    return 'ok';
  }

  Future<String> mail(DoxRequest req) async {
    await Mail.send(
      Message(to: <Address>[Address('a@x.com')], subject: 'hi', text: 'x'),
    );
    return 'ok';
  }
}

void main() {
  late DoxTestClient client;
  String c = testConnection;
  late ArrayTransport sent;

  setUpAll(() async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    Dox().isWebServer = true;
    await remakeTables(c);
    sent = ArrayTransport();
    Mail.configure(
      MailConfig(
        defaultMailer: 'array',
        mailers: <String, Transport>{'array': sent},
        from: Address('app@x.com'),
      ),
    );
    HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest r) {
      r.response.headers.set('set-cookie', 'sid=SECRET7');
      r.response.write('12345');
      r.response.close();
    });
    echo = Uri.parse('http://127.0.0.1:${server.port}');
    client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[ReviewRouter()],
        providers: <DoxProvider>[TelescopeProvider(testConfig(c))],
      ),
    );
  });

  tearDownAll(() async {
    await client.close();
    await Telescope.stop();
  });

  setUp(() => TelescopeStore(c).clear());

  Future<String> allText() async {
    await Telescope.flush();
    List<Map<String, dynamic>> rows = await QueryBuilder.table(
      TelescopeTables.entries,
    ).withConnection(c).get();
    return rows.map((Map<String, dynamic> r) => '${r['content']}').join('\n');
  }

  test('a JSON text answer is stored as JSON, its secrets hidden', () async {
    (await client.get('/json-text')).expectStatus(200);
    StoredEntry req = (await stored(c, EntryType.request)).single;
    expect(req.content['response'], <String, String>{
      'token': '********',
      'name': 'ann',
    });
    expect(await allText(), isNot(contains('T0K3N')));
  });

  test('session and rate limit keys: no id and no value', () async {
    (await client.get('/session')).expectStatus(200);
    List<StoredEntry> cache = await stored(c, EntryType.cache);
    expect(cache.map((StoredEntry e) => e.content['key']), <String>[
      'session:********',
      'session:********',
      'rate_limit:********',
    ]);
    expect(
      cache.map((StoredEntry e) => e.content['value']),
      everyElement(null),
    );
    expect(await allText(), isNot(contains('SID123')));
  });

  test('Redis secrets are hidden', () {
    Telescope.start(testConfig(c));
    String shown(List<Object> command) => redisShown(command);
    expect(shown(<Object>['AUTH', 'user', 'pw']), 'AUTH ********');
    expect(shown(<Object>['HELLO', '3', 'AUTH', 'u', 'pw']), 'HELLO ********');
    expect(
      shown(<Object>['CONFIG', 'SET', 'requirepass', 'pw']),
      'CONFIG SET ********',
    );
    expect(
      shown(<Object>['ACL', 'SETUSER', 'bob', '>pw']),
      'ACL SETUSER ********',
    );
    expect(
      shown(<Object>['MIGRATE', 'h', '6379', '', '0', '5000', 'AUTH', 'pw']),
      'MIGRATE h 6379  0 5000 AUTH ********',
    );
    expect(
      shown(<Object>['SET', 'app:session:SID1', '{"user":1}', 'PX', '100']),
      'SET app:session:******** ******** ******** ********',
    );
    expect(shown(<Object>['GET', 'plain']), 'GET plain');
  });

  test('HTTP client: url secrets and headers hidden, size kept', () async {
    (await client.get('/client')).expectStatus(200);
    StoredEntry e = (await stored(c, EntryType.httpClient)).single;
    expect(e.content['url'], contains('token=********'));
    expect(e.content['url'], contains('page=2'));
    expect(
      (e.content['headers'] as Map<dynamic, dynamic>)['authorization'],
      '********',
    );
    expect((e.content['headers'] as Map<dynamic, dynamic>)['x-a'], 'a');
    expect(
      (e.content['response_headers'] as Map<dynamic, dynamic>)['set-cookie'],
      '********',
    );
    expect(e.content['response_size'], 5);
    String all = await allText();
    for (String secret in <String>['SECRET7', 'SECRET8', 'SECRET9']) {
      expect(all, isNot(contains(secret)));
    }
  });

  test('a restarted mail watcher records each mail once', () async {
    MailWatcher watcher = MailWatcher();
    watcher.start();
    watcher.stop();
    watcher.start();
    watcher.boot();
    (await client.get('/mail')).expectStatus(200);
    expect(await stored(c, EntryType.mail), hasLength(1));
  });

  test('a failed task keeps its error', () async {
    Schedule s = Schedule();
    s.call('broken', () => throw StateError('task broke'));
    Scheduler scheduler = Scheduler(
      tasks: s.tasks,
      store: CacheStore(MemoryDriver()),
      out: StringBuffer(),
      err: StringBuffer(),
    );
    await scheduler.runTask(
      scheduler.tasks.single,
      DateTime.now().toUtc(),
      force: true,
    );
    StoredEntry run = (await stored(c, EntryType.schedule)).single;
    expect(run.content['error'], 'Bad state: task broke');
    StoredEntry error = (await stored(c, EntryType.exception)).single;
    expect(error.batchId, run.batchId);
  });

  test('Inertia pages are views', () async {
    Telescope.runInBatch(() {
      Inertia.renderListener!('Users/Index', <String>['users', 'title']);
    }, batchId: 'inertia');
    Telescope.endBatch('inertia');
    StoredEntry view = (await stored(c, EntryType.view)).single;
    expect(view.content['name'], 'Users/Index');
    expect(view.content['inertia'], isTrue);
    expect(view.content['data'], <String>['users', 'title']);
  });

  test('a restarted gate watcher records each check once', () async {
    GateWatcher watcher = GateWatcher();
    watcher.stop();
    watcher.start();
    watcher.start();
    await Telescope.runInBatch(
      () => Gate.allows(null, 'once'),
      batchId: 'gate',
    );
    Telescope.endBatch('gate');
    expect(await stored(c, EntryType.gate), hasLength(1));
  });

  test('the buffer is bounded in bytes: a full buffer is written first', () {
    Recorder recorder = Recorder(
      TelescopeConfig(maxBufferBytes: 1000),
      TelescopeStore(c),
    );
    IncomingEntry entry(int size) {
      IncomingEntry e = IncomingEntry(EntryType.log, <String, Object?>{});
      stateOf(e).size = size;
      return e;
    }

    for (int i = 0; i < 5; i++) {
      recorder.add(entry(300));
    }
    // the 4th entry started a write of the first 3, so it fit
    expect(recorder.dropped, 0);
    // one that can never fit is dropped
    recorder.add(entry(2000));
    expect(recorder.dropped, 1);
    recorder.cancel();
  });
}
