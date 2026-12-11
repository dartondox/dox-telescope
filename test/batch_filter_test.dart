import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/entry.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/recorder.dart';
import 'package:test/test.dart';

import 'support.dart';

class SlowRouter extends Router {
  @override
  void register() {
    Route.get('slow-fail', slowFail);
    Route.get('slow-ok', slowOk);
    Route.get('slow-fail-2', slowFail2);
    Route.get('fast-fail', (DoxRequest req) => throw StateError('fast'));
  }

  /// a query, then 200 ms, then an error
  Future<String> slowFail2(DoxRequest req) async {
    await QueryBuilder.query('SELECT 3');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    throw StateError('late 2');
  }

  /// a query, a wait longer than the flush interval, then an error
  Future<String> slowFail(DoxRequest req) async {
    await QueryBuilder.query('SELECT 1');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    throw StateError('late');
  }

  Future<String> slowOk(DoxRequest req) async {
    await QueryBuilder.query('SELECT 2');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return 'ok';
  }
}

bool hasError(List<IncomingEntry> batch) =>
    batch.any((IncomingEntry e) => e.type == EntryType.exception);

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
        routers: <Router>[SlowRouter()],
        providers: <DoxProvider>[
          TelescopeProvider(testConfig(c, filterBatch: hasError)),
        ],
      ),
    );
  });

  tearDownAll(() async {
    await client.close();
    await Telescope.stop();
  });

  test('the batch filter sees the whole request, also a slow one', () async {
    (await client.get('/slow-ok')).expectStatus(200);
    (await client.get('/slow-fail')).expectStatus(500);
    List<StoredEntry> requests = await stored(c, EntryType.request);
    expect(requests.map((StoredEntry e) => e.content['uri']), <String>[
      '/slow-fail',
    ]);
    List<StoredEntry> queries = await stored(c, EntryType.query);
    // the query ran 100 ms before the error, many flushes before
    expect(queries.map((StoredEntry e) => e.content['sql']), <String>[
      'SELECT 1',
    ]);
  });

  test('a fast request that ends does not end a slow one', () async {
    await TelescopeStore(c).clear();
    Future<TestResponse> slow = client.get('/slow-fail-2');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    (await client.get('/fast-fail')).expectStatus(500);
    (await slow).expectStatus(500);
    List<StoredEntry> requests = await stored(c, EntryType.request);
    expect(
      requests.map((StoredEntry e) => e.content['uri']),
      containsAll(<String>['/slow-fail-2', '/fast-fail']),
    );
    StoredEntry slowReq = requests.firstWhere(
      (StoredEntry e) => e.content['uri'] == '/slow-fail-2',
    );
    List<StoredEntry> batch = await TelescopeStore(c).batch(slowReq.batchId);
    expect(
      batch.map((StoredEntry e) => e.content['sql']),
      contains('SELECT 3'),
    );
  });

  test('a batch that never ends is written after its max age', () async {
    await TelescopeStore(c).clear();
    Recorder recorder = Recorder(
      testConfig(c, filterBatch: hasError),
      TelescopeStore(c),
      maxBatchAge: const Duration(milliseconds: 50),
    );
    recorder.openBatch('never');
    IncomingEntry never = IncomingEntry(EntryType.exception, <String, Object?>{
      'class': 'X',
    }, batchId: 'never');
    stateOf(never)
      ..json = '{"class":"X"}'
      ..size = 13;
    recorder.add(never);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await recorder.flush(held: false);
    expect(await TelescopeStore(c).list(EntryType.exception), hasLength(1));
    recorder.cancel();
  });
}
