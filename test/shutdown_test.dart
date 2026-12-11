import 'dart:io';

import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:test/test.dart';

import 'support.dart';

/// like the ORMProvider of the app template: it closes the pools in
/// its shutdown(), and it comes first
class ClosingOrmProvider extends DoxProvider {
  ClosingOrmProvider(this.config);

  final DatabaseConfig config;

  @override
  void setup() => SqlQueryBuilder.initializeWithDatabaseConfig(config);

  @override
  Future<void> shutdown() => SqlQueryBuilder.close();
}

class PingRouter extends Router {
  @override
  void register() => Route.get('ping', (DoxRequest req) => 'pong');
}

void main() {
  test('the last entries are written before the ORM closes', () async {
    Directory dir = Directory.systemTemp.createTempSync('telescope_stop_');
    addTearDown(() => dir.deleteSync(recursive: true));
    ConnectionConfig file = ConnectionConfig(
      driver: Driver.sqlite,
      database: '${dir.path}/t.sqlite',
      debug: false,
    );
    DatabaseConfig config = DatabaseConfig(
      connection: 'main',
      connections: <String, ConnectionConfig>{'main': file},
    );
    DBDriver setup = file.createDriver();
    await TelescopeTables.up(Schema(setup));
    await setup.close();
    Dox().isWebServer = true;
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[PingRouter()],
        providers: <DoxProvider>[
          ClosingOrmProvider(config),
          TelescopeProvider(
            TelescopeConfig(
              enabled: true,
              filter: keepAll,
              // long: only the shutdown writes
              flushInterval: const Duration(minutes: 5),
            ),
          ),
        ],
      ),
    );
    (await client.get('/ping')).expectStatus(200);
    await client.close();
    DBDriver after = file.createDriver();
    addTearDown(after.close);
    List<Map<String, dynamic>> rows = await after.query(
      'SELECT type FROM telescope_entries',
    );
    expect(rows.map((Map<String, dynamic> r) => r['type']), <String>[
      'requests',
    ]);
  });
}
