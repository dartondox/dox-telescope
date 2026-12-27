import 'dart:convert';

import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_queue/dox_queue.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:test/test.dart';

import 'support.dart';

const String secret = 'card-4111-secret';

class SecretJob extends DoxJob with ShouldBeEncrypted, InteractsWithQueue {
  SecretJob({this.card = secret, this.mode = 'ok'});

  final String card;
  final String mode;

  @override
  int get tries => mode == 'retry' ? 2 : 1;

  @override
  Future<void> handle() async {
    if (mode == 'fail') this.fail(StateError('refused $card'));
    if (mode == 'throw' || mode == 'retry') throw StateError('refused $card');
  }
}

final JobRegistry registry = JobRegistry(<JobCodec>[
  JobCodec(
    'SecretJob',
    SecretJob,
    (DoxJob job) => <String, Object?>{
      'card': (job as SecretJob).card,
      'mode': job.mode,
    },
    (Map<String, Object?> data) =>
        SecretJob(card: data['card'] as String, mode: data['mode'] as String),
  ),
  // a job that can not be decoded: the error quotes the data
  JobCodec(
    'BrokenJob',
    BrokenJob,
    (DoxJob job) => <String, Object?>{'card': secret},
    (Map<String, Object?> data) =>
        throw FormatException('bad card ${data['card']}'),
  ),
]);

class BrokenJob extends DoxJob with ShouldBeEncrypted {
  @override
  Future<void> handle() async {}
}

/// keeps the pushed jobs in a list
class ListDriver extends QueueDriver implements QueueDriverFactory {
  final List<JobPayload> jobs = <JobPayload>[];
  final List<String> failures = <String>[];

  @override
  QueueDriver create(QueueConfig config, {String? name}) => this;

  @override
  Future<void> push(
    JobPayload payload, {
    Duration delay = Duration.zero,
  }) async => jobs.add(payload);

  @override
  Future<void> delete(ReservedJob job) async {}

  @override
  Future<void> release(ReservedJob job, Duration delay) async =>
      jobs.add(job.payload);

  @override
  Future<void> fail(ReservedJob job, String error) async => failures.add(error);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  /// a worker runs every job, also the ones it puts back
  Future<void> work() async {
    Worker worker = Worker(driver: this, jobs: registry);
    Map<String, int> tries = <String, int>{};
    while (jobs.isNotEmpty) {
      JobPayload job = jobs.removeAt(0);
      int attempts = tries[job.id] = (tries[job.id] ?? 0) + 1;
      await worker.process(ReservedJob(job, attempts: attempts, ref: 0));
    }
  }
}

class SecretRouter extends Router {
  @override
  void register() {
    Route.get('sync', sync);
  }

  // the error leaves the job and the request: Dox reports it too
  Future<String> sync(DoxRequest req) async {
    await Queue.dispatchSync(SecretJob(mode: 'throw'));
    return 'no';
  }
}

/// every stored entry of every type, as text
Future<String> everything(String connection) async {
  await Telescope.flush();
  StringBuffer all = StringBuffer();
  for (EntryType type in EntryType.values) {
    for (StoredEntry e in await stored(connection, type)) {
      all.writeln(
        '${type.name} ${jsonEncode(e.content)} '
        '${await TelescopeStore(connection).tagsOf(e.uuid)}',
      );
    }
  }
  return all.toString();
}

void main() {
  late DoxTestClient client;
  String c = testConnection;

  setUpAll(() async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    Dox().isWebServer = true;
    await remakeTables(c);
    client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[SecretRouter()],
        providers: <DoxProvider>[TelescopeProvider(testConfig(c))],
      ),
    );
  });

  tearDownAll(() async {
    await client.close();
    await Telescope.stop();
  });

  late ListDriver driver;

  setUp(() async {
    await TelescopeStore(c).clear();
    driver = ListDriver();
    Queue.extend('list', driver);
    Queue.configure(QueueConfig(driver: 'list', jobs: registry));
  });

  /// the statuses of the job entries, which must all have no values
  Future<List<Object?>> statuses() async {
    List<Object?> found = <Object?>[];
    for (StoredEntry e in await stored(c, EntryType.job)) {
      expect(e.content['name'], isNotNull);
      expect(e.content['queue'], 'default');
      expect(e.content['data'], 'encrypted');
      if (e.content['error'] != null) {
        expect(e.content['error'], 'encrypted');
      }
      found.add(e.content['status']);
    }
    return found;
  }

  for (MapEntry<String, List<String>> run in <String, List<String>>{
    'ok': <String>['pending', 'processed'],
    'throw': <String>['pending', 'failed'],
    'fail': <String>['pending', 'failed'],
    'retry': <String>['pending', 'released', 'failed'],
  }.entries) {
    test('a worker job stores no values: ${run.key}', () async {
      await SecretJob(mode: run.key).dispatch();
      await driver.work();
      expect(await statuses(), run.value);
      expect(await everything(c), isNot(contains(secret)));
    });
  }

  test('a chain stores no values', () async {
    await Queue.chain(<DoxJob>[SecretJob(), SecretJob()]).dispatch();
    await driver.work();
    expect(await statuses(), <String>[
      'pending',
      'pending',
      'processed',
      'processed',
    ]);
    expect(await everything(c), isNot(contains(secret)));
  });

  test('a batch event and a log stores no error text', () async {
    Object? error;
    QueueEvent.listen(QueueEventType.failed, (QueueEvent e) => error = e.error);
    await SecretJob(mode: 'throw').dispatch();
    await driver.work();
    await QueueEvent(
      QueueEventType.batchFailed,
      batch: Batch(
        id: 'b1',
        name: 'import',
        totalJobs: 1,
        pendingJobs: 1,
        failedJobs: 1,
        createdAt: DateTime.now(),
      ),
      error: error,
    ).fire();
    Telescope.dump(<String, Object?>{
      'seen': <Object?>['$error'],
    });
    expect(
      (await stored(c, EntryType.batch)).single.content['error'],
      'encrypted',
    );
    expect(await everything(c), isNot(contains(secret)));
  });

  test('a job that can not be decoded stores no error text', () async {
    // a worker process: the line it logs before the event is not recorded
    Dox().isWebServer = false;
    addTearDown(() => Dox().isWebServer = true);
    await BrokenJob().dispatch();
    await driver.work();
    expect(driver.failures.single, contains(secret));
    StoredEntry job = (await stored(c, EntryType.job)).last;
    expect(job.content['error'], 'FormatException: the job can not be read');
    expect(await everything(c), isNot(contains(secret)));
  });

  test('a job run at once stores no values, also in its request', () async {
    Queue.configure(QueueConfig(jobs: registry));
    (await client.get('/sync')).expectStatus(500);
    expect(
      (await stored(c, EntryType.job)).single.content['data'],
      'encrypted',
    );
    expect(await stored(c, EntryType.exception), isNotEmpty);
    expect(await everything(c), isNot(contains(secret)));
  });
}
