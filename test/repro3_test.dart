import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:test/test.dart';

import 'support.dart';

class AppRouter extends Router {
  @override
  void register() => Route.get('x', (DoxRequest req) => 'x');
}

dynamic blockAll(DoxRequest req) => response('blocked').statusCode(401);

void main() {
  test('F: app globalMiddleware guards the dashboard too', () async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    await remakeTables('telescope');
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[AppRouter()],
        globalMiddleware: <dynamic>[blockAll],
        providers: <DoxProvider>[
          TelescopeProvider(
            TelescopeConfig(
              enabled: true,
              connection: 'telescope',
              authorize: allowAll,
            ),
          ),
        ],
      ),
    );
    (await client.get('/x')).expectStatus(401);
    (await client.get('/telescope/requests')).expectStatus(401);
    await client.close();
  });
}
