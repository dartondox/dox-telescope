import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:test/test.dart';

import 'support.dart';

class SlowRouter extends Router {
  @override
  void register() {
    Route.get('slow-fail', slowFail);
    Route.get('slow-ok', slowOk);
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
}
