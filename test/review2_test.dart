import 'dart:io' show IOOverrides, Stdout, exitCode;
import 'dart:async';
import 'dart:convert';

import 'package:dox_auth/dox_auth.dart' show Gate;
import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_inertia/dox_inertia.dart' show Inertia;
import 'package:dox_mailer/dox_mailer.dart'
    show Notification, NotificationChannel;
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_queue/dox_queue.dart';
import 'package:dox_scheduler/dox_scheduler.dart';
import 'package:dox_cache/dox_cache.dart' show CacheStore, MemoryDriver;
import 'package:dox_telescope/commands.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/telescope.dart' show startTelescopeWith;
import 'package:dox_telescope/src/watchers/package_watchers.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/shaper.dart';
import 'package:dox_view/dox_view.dart';
import 'package:ioredis/ioredis.dart';
import 'package:test/test.dart';

import 'support.dart';

class LeakRouter extends Router {
  @override
  void register() {
    Route.get('big', big);
    Route.get('q', (DoxRequest req) => 'ok');
  }

  String big(DoxRequest req) => jsonEncode(<String, Object?>{
    'access_token': 'TOPSECRET',
    'items': List<String>.filled(30000, 'xxxxxxxxxx'),
  });
}

/// a model whose own hidden column changed
class Secretive extends Model<Secretive> {
  @override
  String get tableName => 'secretives';

  @override
  List<String> get hidden => <String>['remember_token'];

  @override
  Map<String, dynamic> getChanges() => <String, dynamic>{
    'name': 'ann',
    'remember_token': 'R3M3MB3R',
  };
}

/// counts how often it is made into text
class Counted {
  static int texts = 0;

  @override
  String toString() {
    texts++;
    return 'counted';
  }
}

class CountedEntry extends TelescopeEntry {
  @override
  EntryType get type => EntryType.event;

  @override
  Map<String, Object?> toJson() => <String, Object?>{'value': Counted()};
}

/// a store whose writes never end
class HungStore extends TelescopeStore {
  HungStore() : super('telescope');

  @override
  Future<void> insert(List<IncomingEntry> entries) => Completer<void>().future;

  @override
  Future<(bool, Set<String>)> state() async => (false, <String>{});
}

class QuietJob extends DoxJob {
  @override
  Future<void> handle() async {}
}

void main() {
  String c = testConnection;
  late DoxTestClient client;

  setUpAll(() async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    Dox().isWebServer = true;
    await remakeTables(c);
    client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[LeakRouter()],
        providers: <DoxProvider>[TelescopeProvider(testConfig(c))],
      ),
    );
  });

  tearDownAll(() async {
    await client.close();
    await Telescope.stop();
  });

  setUp(() async {
    Telescope.start(testConfig(c));
    await TelescopeStore(c).clear();
  });

  test('A2/A3: no secret of a big JSON answer or of a bracket key', () async {
    await client.get('/big');
    await client.get('/q?user[password]=PW1&password[]=PW2&token=T3');
    await client.get('/q?pass%77ord=PW4&%zz=1');
    List<StoredEntry> requests = await stored(c, EntryType.request);
    expect(requests, hasLength(3));
    String all = jsonEncode(<Object?>[
      for (StoredEntry e in requests) e.content,
    ]);
    for (String secret in <String>['TOPSECRET', 'PW1', 'PW2', 'T3', 'PW4']) {
      expect(all, isNot(contains(secret)), reason: secret);
    }
    expect(requests.first.content['response'], startsWith('[json, '));
  });

  test('A4: the hidden columns of a model stay out of its changes', () async {
    await Telescope.runInBatch(() async {
      recordModelEvent(ModelEvent.updated, Secretive()..tempIdValue = 1);
    }, batchId: 'm');
    Telescope.endBatch('m');
    StoredEntry e = (await stored(c, EntryType.model)).single;
    expect(e.content['changes'], <String, Object?>{'name': 'ann'});
  });

  test('A5: an entry that the filter drops is never shaped', () async {
    Telescope.start(
      testConfig(
        c,
        watchers: <Watcher>[DumpWatcher(), _EventWatcher()],
        filter: (IncomingEntry e) => false,
      ),
    );
    // a first entry: it is decided at the write, which reads the state
    Telescope.runInBatch(() => Telescope.dump('warm'));
    await Telescope.flush();
    Counted.texts = 0;
    Telescope.runInBatch(() => Telescope.record(CountedEntry()));
    expect(Counted.texts, 0);
  });

  test('A6b: many long numbers or hidden keys keep the short fields', () {
    Shaper s = Shaper(
      hiddenFields: <String>{},
      maxValueBytes: 16 * 1024,
      maxEntryBytes: 64 * 1024,
    );
    Map<String, Object?> out = s.shape(<String, Object?>{
      'sql': 'select * from t where id in (...)',
      'time': 2500.0,
      'slow': true,
      'bindings': <int>[for (int i = 0; i < 4000; i++) 1734567890123456789 + i],
    });
    expect(out['slow'], isTrue);
    expect(out.containsKey('preview'), isFalse);
    expect(utf8.encode(s.json).length, lessThanOrEqualTo(64 * 1024));
    Shaper h = Shaper(
      hiddenFields: <String>{'password'},
      maxValueBytes: 16 * 1024,
      maxEntryBytes: 4096,
    );
    Map<String, Object?> o2 = h.shape(<String, Object?>{
      'slow': true,
      'items': <Object?>[
        for (int i = 0; i < 400; i++)
          <String, Object?>{'password': 'x', 'q': '"'},
      ],
    });
    expect(o2['slow'], isTrue);
    expect(utf8.encode(h.json).length, lessThanOrEqualTo(4096));
  });

  test('A6c: many empty maps or infinite numbers keep the short fields', () {
    for (Object? item in <Object?>[
      <String, Object?>{},
      <Object?>[],
      double.negativeInfinity,
    ]) {
      Shaper s = Shaper(
        hiddenFields: <String>{},
        maxValueBytes: 16 * 1024,
        maxEntryBytes: 64 * 1024,
      );
      Map<String, Object?> out = s.shape(<String, Object?>{
        'slow': true,
        'list': List<Object?>.filled(30000, item),
      });
      expect(out['slow'], isTrue, reason: '$item');
      expect(utf8.encode(s.json).length, lessThanOrEqualTo(64 * 1024));
    }
  });

  test('A6: a truncated entry fits, and its size is the real size', () {
    Shaper shaper = Shaper(
      hiddenFields: <String>{},
      maxValueBytes: 1 << 30,
      maxEntryBytes: 65536,
    );
    shaper.shape(<String, Object?>{'a': '"' * 200000});
    expect(Shaper.utf8Length(shaper.json), lessThanOrEqualTo(65536));
    expect(shaper.used, Shaper.utf8Length(shaper.json));
  });

  test('A7: one-slot hooks keep the listener that was there', () {
    List<String> seen = <String>[];
    Notification.sentListener = (
      Object w,
      Notification n,
      NotificationChannel ch,
      Object? e,
    ) => seen.add('note');
    RedisConnection.commandListener = (List<Object> cmd, Duration d) =>
        seen.add('redis');
    DoxHttpClient.requestListener = (
      String m,
      Uri u,
      Map<String, String> h,
      DoxHttpClientResponseHead? r,
      Duration d,
    ) => seen.add('http');
    ViewEngine.renderListener = (String n, Map<String, Object?> d) =>
        seen.add('view');
    Inertia.renderListener = (String n, List<String> p) => seen.add('inertia');
    Future<TaskOutcome> outer(ScheduledTask t, TaskRun run) {
      seen.add('around');
      return run();
    }

    Scheduler.around = outer;
    List<Watcher> watchers = <Watcher>[
      NotificationWatcher(),
      RedisWatcher(),
      HttpClientWatcher(),
      ViewWatcher(),
      InertiaWatcher(),
      ScheduleWatcher(),
    ];
    for (Watcher w in watchers) {
      w.start();
    }
    Notification.sentListener!('a', _Hello(), const _Ch(), null);
    RedisConnection.commandListener!(<Object>['GET', 'k'], Duration.zero);
    DoxHttpClient.requestListener!(
      'GET',
      Uri.parse('http://x'),
      <String, String>{},
      null,
      Duration.zero,
    );
    ViewEngine.renderListener!('v', <String, Object?>{});
    Inertia.renderListener!('i', <String>[]);
    expect(seen, <String>['note', 'redis', 'http', 'view', 'inertia']);
    for (Watcher w in watchers) {
      w.stop();
    }
    expect(Scheduler.around, same(outer));
    expect(Notification.sentListener, isNotNull);
    ViewEngine.renderListener!('v', <String, Object?>{});
    expect(seen.last, 'view');
    Notification.sentListener = null;
    RedisConnection.commandListener = null;
    DoxHttpClient.requestListener = null;
    ViewEngine.renderListener = null;
    Inertia.renderListener = null;
    Scheduler.around = null;
  });

  test('A8: a retried try and a pending job outside a job are kept', () async {
    Dox().isWebServer = false;
    addTearDown(() => Dox().isWebServer = true);
    QuietJob job = QuietJob();
    await QueueEvent(
      QueueEventType.exceptionOccurred,
      job: job,
      name: 'QuietJob',
      attempts: 1,
      error: StateError('try 1'),
      stack: StackTrace.current,
    ).fire();
    await QueueEvent(
      QueueEventType.queued,
      job: job,
      name: 'QuietJob',
      id: 'next',
    ).fire();
    StoredEntry error = (await stored(c, EntryType.exception)).single;
    expect(error.content['message'], 'Bad state: try 1');
    StoredEntry pending = (await stored(c, EntryType.job)).single;
    expect(pending.content['status'], 'pending');
  });

  test('A9: a bad url or DB_CONNECTION is an error, not SQLite', () async {
    List<String> lines = <String>[];
    FakeStderr errors = FakeStderr();
    await IOOverrides.runZoned(
      () => runZoned(
        () => TelescopeClearCommand().run(<String>['--url=nope://x']),
        zoneSpecification: ZoneSpecification(
          print: (Zone self, ZoneDelegate parent, Zone zone, String line) =>
              lines.add(line),
        ),
      ),
      stderr: () => errors,
    );
    expect(exitCode, isNot(0));
    expect(errors.lines.join(), contains('not valid'));
    expect(lines, isEmpty);
    exitCode = 0;
  });

  test('A10: stop does not wait for a hung write', () async {
    startTelescopeWith(testConfig(c), HungStore());
    Telescope.runInBatch(() => Telescope.dump('x'), batchId: 'h');
    Telescope.endBatch('h');
    Stopwatch watch = Stopwatch()..start();
    await Telescope.stop();
    expect(watch.elapsed, lessThan(const Duration(seconds: 8)));
  });

  test('A10: prune works in chunks', () async {
    TelescopeStore store = TelescopeStore(c);
    await store.insert(<IncomingEntry>[
      for (int i = 0; i < 7; i++)
        IncomingEntry(EntryType.log, <String, Object?>{'i': i}),
    ]);
    await store.keepNewest(2, chunk: 2);
    List<StoredEntry> left = await store.list(EntryType.log);
    expect(left.map((StoredEntry e) => e.content['i']), <int>[6, 5]);
    await store.pruneBefore(
      DateTime.now().toUtc().add(const Duration(hours: 1)),
      chunk: 1,
    );
    expect(await store.list(EntryType.log), isEmpty);
  });

  test('A11: after Gate.flush and forgetListeners, start records again, '
      'once', () async {
    GateWatcher gate = GateWatcher()..start();
    gate.start();
    Gate.flush();
    gate.start();
    JobWatcher jobs = JobWatcher()..start();
    QueueEvent.forgetListeners();
    jobs.start();
    jobs.start();
    await Telescope.runInBatch(() async {
      await Gate.allows(null, 'after-flush');
      await QueueEvent(
        QueueEventType.queued,
        job: QuietJob(),
        name: 'QuietJob',
      ).fire();
    }, batchId: 'g');
    Telescope.endBatch('g');
    expect(await stored(c, EntryType.gate), hasLength(1));
    expect(await stored(c, EntryType.job), hasLength(1));
  });

  test('A12: a broken tag or filter never reaches a job or a task', () async {
    Telescope.start(
      testConfig(
        c,
        filter: (IncomingEntry e) => throw StateError('filter'),
        tag: (IncomingEntry e) => throw StateError('tag'),
      ),
    );
    JobWatcher().start();
    await Queue.dispatchSync(QuietJob());
    Schedule s = Schedule();
    s.call('t', () {});
    Scheduler scheduler = Scheduler(
      tasks: s.tasks,
      store: CacheStore(MemoryDriver()),
      out: StringBuffer(),
      err: StringBuffer(),
    );
    ScheduleWatcher watcher = ScheduleWatcher()..start();
    addTearDown(watcher.stop);
    expect(
      await scheduler.runTask(s.tasks.single, DateTime.now(), force: true),
      TaskOutcome.ran,
    );
  });
}

class _EventWatcher extends Watcher {
  @override
  EntryType get type => EntryType.event;

  @override
  void start() {}

  @override
  void stop() {}
}

class _Hello extends Notification {
  @override
  List<NotificationChannel> via(Object notifiable) =>
      const <NotificationChannel>[];
}

class _Ch implements NotificationChannel {
  const _Ch();

  @override
  Future<void> send(Object notifiable, Notification notification) async {}
}

/// keeps what a command writes to stderr
class FakeStderr implements Stdout {
  final List<String> lines = <String>[];

  @override
  void writeln([Object? object = '']) => lines.add('$object');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
