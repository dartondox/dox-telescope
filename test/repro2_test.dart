import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:test/test.dart';

import 'support.dart';

class AppRouter extends Router {
  @override
  void register() {
    Route.get('health', health);
  }

  Future<String> health(DoxRequest req) async {
    await QueryBuilder.query('SELECT 42');
    return 'ok';
  }
}

Future<DoxRequest> authLike(DoxRequest req) async {
  await QueryBuilder.query('SELECT 7');
  return req;
}

void main() {
  late DoxTestClient client;
  String c = testConnection;

  setUpAll(() async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    await remakeTables(c);
    client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[AppRouter()],
        providers: <DoxProvider>[
          TelescopeProvider(
            TelescopeConfig(
              enabled: true,
              connection: c,
              authorize: allowAll,
              filter: keepAll,
              middleware: <Object>[authLike],
              ignorePaths: <String>['/health'],
              flushInterval: const Duration(milliseconds: 5),
            ),
          ),
        ],
      ),
    );
  });

  tearDownAll(() async {
    await client.close();
    await Telescope.stop();
  });

  setUp(() async {
    Dox().isWebServer = true;
    await TelescopeStore(c).clear();
  });

  test('D: queries of an ignored path are not recorded', () async {
    (await client.get('/health')).expectStatus(200);
    List<StoredEntry> q = await stored(c, EntryType.query);
    expect(q.map((StoredEntry e) => e.content['sql']), isEmpty);
  });

  test('E: dashboard middleware queries are not recorded', () async {
    (await client.get('/telescope/requests')).expectStatus(200);
    List<StoredEntry> q = await stored(c, EntryType.query);
    expect(q.map((StoredEntry e) => e.content['sql']), isEmpty);
  });
}
