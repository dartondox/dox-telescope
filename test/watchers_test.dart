import 'dart:io';

import 'package:dox_auth/dox_auth.dart' show Gate;
import 'package:dox_cache/dox_cache.dart';
import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_mailer/dox_mailer.dart'
    show Notification, NotificationChannel;
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_queue/dox_queue.dart';
import 'package:dox_scheduler/dox_scheduler.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_view/dox_view.dart';
import 'package:ioredis/ioredis.dart';
import 'package:test/test.dart';

import 'support.dart';

class CountJob extends DoxJob {
  CountJob({this.fail = false});

  final bool fail;

  @override
  Future<void> handle() async {
    await QueryBuilder.query('SELECT 1');
    if (fail) throw StateError('job failed');
  }
}

class OkChannel implements NotificationChannel {
  const OkChannel();

  @override
  Future<void> send(Object notifiable, Notification notification) async {}
}

class Hello extends Notification {
  const Hello();

  @override
  List<NotificationChannel> via(Object notifiable) =>
      const <NotificationChannel>[OkChannel()];
}

late Uri echoServer;

class WatchRouter extends Router {
  @override
  void register() {
    Route.get('all', all);
    Route.get('job-fails', jobFails);
  }

  Future<String> all(DoxRequest req) async {
    CacheStore cache = CacheStore(MemoryDriver());
    await cache.put('k', <String, String>{'password': 'p', 'a': 'b'});
    await cache.get('k');
    await cache.get('nope');
    await cache.forget('k');
    ViewEngine views = ViewEngine(
      MemoryTemplateLoader(<String, String>{'hello': 'Hi {{ name }}'}),
    );
    views.render('hello', <String, Object?>{'name': 'Ann'});
    await Gate.allows(null, 'see-all');
    DoxHttpClient client = DoxHttpClient();
    await client.get(echoServer.resolve('/x'));
    client.close();
    await Notification.send(<Object>['ann'], const Hello());
    await Queue.dispatchSync(CountJob());
    String? redisPort = env['REDIS_PORT'];
    if (redisPort != null) {
      Redis redis = Redis(RedisOptions(port: int.parse(redisPort)));
      await redis.get('telescope-test');
      await redis.disconnect();
    }
    return 'ok';
  }

  Future<String> jobFails(DoxRequest req) async {
    try {
      await Queue.dispatchSync(CountJob(fail: true));
    } catch (_) {
      return 'caught';
    }
    return 'no';
  }
}

void main() {
  late DoxTestClient client;
  String c = testConnection;

  setUpAll(() async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    // like a real server: entries outside a batch are kept too
    Dox().isWebServer = true;
    await remakeTables(c);
    HttpServer echo = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    echo.listen((HttpRequest r) => r.response.close());
    echoServer = Uri.parse('http://127.0.0.1:${echo.port}');
    client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[WatchRouter()],
        providers: <DoxProvider>[TelescopeProvider(testConfig(c))],
      ),
    );
  });

  tearDownAll(() async {
    await client.close();
    await Telescope.stop();
  });

  setUp(() => TelescopeStore(c).clear());

  test('every watcher records inside the batch of the request', () async {
    (await client.get('/all')).expectStatus(200);
    String batch = (await stored(c, EntryType.request)).single.batchId;

    List<StoredEntry> cache = await stored(c, EntryType.cache);
    expect(cache.map((StoredEntry e) => e.content['type']), <String>[
      'set',
      'hit',
      'missed',
      'forget',
    ]);
    expect(cache.first.content['value'], <String, String>{
      'password': '********',
      'a': 'b',
    });
    StoredEntry view = (await stored(c, EntryType.view)).single;
    expect(view.content['name'], 'hello');
    expect(view.content['data'], <String>['name']);
    StoredEntry gate = (await stored(c, EntryType.gate)).single;
    expect(gate.content['ability'], 'see-all');
    expect(gate.content['result'], 'denied');
    StoredEntry http = (await stored(c, EntryType.httpClient)).single;
    expect(http.content['method'], 'GET');
    expect(http.content['status'], 200);
    expect(http.content['url'], echoServer.resolve('/x').toString());
    StoredEntry note = (await stored(c, EntryType.notification)).single;
    expect(note.content['notification'], 'Hello');
    expect(note.content['channel'], 'OkChannel');
    StoredEntry job = (await stored(c, EntryType.job)).single;
    expect(job.content['name'], 'CountJob');
    expect(job.content['status'], 'processed');
    if (env['REDIS_PORT'] != null) {
      StoredEntry redis = (await stored(c, EntryType.redis)).firstWhere(
        (StoredEntry e) => '${e.content['command']}'.startsWith('GET'),
      );
      expect(redis.content['command'], 'GET telescope-test');
      expect(redis.batchId, batch);
    }

    for (StoredEntry e in <StoredEntry>[...cache, view, gate, http, note]) {
      expect(e.batchId, batch, reason: '${e.type}');
    }
    // the job is a batch of its own, with its query
    expect(job.batchId, isNot(batch));
    List<StoredEntry> jobBatch = await TelescopeStore(c).batch(job.batchId);
    expect(
      jobBatch.map((StoredEntry e) => e.type),
      containsAll(<EntryType>[EntryType.job, EntryType.query]),
    );
    // the dashboard lists them on the request page
    TestResponse page = await client.get(
      '/telescope/requests/${(await stored(c, EntryType.request)).single.uuid}',
    );
    for (String title in <String>[
      tabLabel('Cache', 4),
      tabLabel('Views', 1),
      tabLabel('Gates', 1),
      tabLabel('HTTP Client', 1),
      tabLabel('Notifications', 1),
    ]) {
      expect(page.body, contains(title));
    }
  });

  test('a failed job is a failed job and an exception', () async {
    (await client.get('/job-fails')).expectStatus(200).expectBody('caught');
    StoredEntry job = (await stored(c, EntryType.job)).single;
    expect(job.content['status'], 'failed');
    expect(job.content['error'], contains('job failed'));
    StoredEntry error = (await stored(c, EntryType.exception)).single;
    expect(error.batchId, job.batchId);
    expect(await TelescopeStore(c).tagsOf(job.uuid), contains('failed'));
  });

  test('a scheduled task is a batch with its outcome', () async {
    Schedule s = Schedule();
    s.call('ping-db', () => QueryBuilder.query('SELECT 1'));
    s.call('broken', () => throw StateError('task broke'));
    Scheduler scheduler = Scheduler(
      tasks: s.tasks,
      store: CacheStore(MemoryDriver()),
      out: StringBuffer(),
      err: StringBuffer(),
    );
    DateTime now = DateTime.now().toUtc();
    await scheduler.runTask(scheduler.tasks[0], now, force: true);
    await scheduler.runTask(scheduler.tasks[1], now, force: true);
    List<StoredEntry> runs = await stored(c, EntryType.schedule);
    expect(runs.map((StoredEntry e) => e.content['outcome']), <String>[
      'ran',
      'failed',
    ]);
    expect(runs.first.content['expression'], '* * * * *');
    List<StoredEntry> batch = await TelescopeStore(c).batch(runs.first.batchId);
    expect(batch.map((StoredEntry e) => e.type), contains(EntryType.query));
    expect(await TelescopeStore(c).tagsOf(runs.last.uuid), contains('failed'));
  });

  test(
    'a worker keeps batch events and jobs that failed before they ran',
    () async {
      Dox().isWebServer = false;
      addTearDown(() => Dox().isWebServer = true);
      Batch batch(int failed) => Batch(
        id: 'b1',
        name: 'import',
        totalJobs: 3,
        pendingJobs: 0,
        failedJobs: failed,
        createdAt: DateTime.now(),
      );
      await QueueEvent(QueueEventType.batchDispatched, batch: batch(0)).fire();
      await QueueEvent(QueueEventType.batchFinished, batch: batch(0)).fire();
      await QueueEvent(
        QueueEventType.batchFailed,
        batch: batch(1),
        error: StateError('one failed'),
      ).fire();
      await QueueEvent(QueueEventType.batchCancelled, batch: batch(1)).fire();
      List<StoredEntry> batches = await stored(c, EntryType.batch);
      expect(batches.map((StoredEntry e) => e.content['status']), <String>[
        'dispatched',
        'finished',
        'failed',
        'cancelled',
      ]);
      expect(batches[2].content['error'], 'Bad state: one failed');
      expect(batches[2].content['failed_jobs'], 1);
      expect(
        await TelescopeStore(c).tagsOf(batches[2].uuid),
        contains('failed'),
      );
      // a job the worker could not read: no job object, no job zone
      await QueueEvent(
        QueueEventType.failed,
        name: 'Gone',
        id: 'j1',
        queue: 'default',
        attempts: 3,
        error: StateError('no codec'),
        stack: StackTrace.current,
      ).fire();
      StoredEntry job = (await stored(c, EntryType.job)).single;
      expect(job.content['status'], 'failed');
      expect(job.content['name'], 'Gone');
      StoredEntry error = (await stored(c, EntryType.exception)).single;
      expect(error.batchId, job.batchId);
    },
  );

  test('outside a request, job or task a worker records nothing', () async {
    Dox().isWebServer = false;
    addTearDown(() => Dox().isWebServer = true);
    await QueryBuilder.query('SELECT 1');
    Telescope.dump('loose');
    expect(await stored(c, EntryType.query), isEmpty);
    expect(await stored(c, EntryType.dump), isEmpty);
  });
}
