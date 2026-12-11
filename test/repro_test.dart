import 'dart:convert';

import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/shaper.dart';
import 'package:test/test.dart';

import 'support.dart';

class AppRouter extends Router {
  @override
  void register() {
    Route.get('q', (DoxRequest req) => 'ok');
    Route.post('echo', (DoxRequest req) => req.all());
    Route.get('boom', (DoxRequest req) => throw StateError('x'));
  }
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
        routers: <Router>[AppRouter()],
        providers: <DoxProvider>[
          TelescopeProvider(
            TelescopeConfig(
              enabled: true,
              connection: c,
              authorize: allowAll,
              // production-like: keep only problems, monitored tags win
              filter: TelescopeConfig.onlyProblems,
              tag: (IncomingEntry e) => <String>['watch-me'],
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

  test('A: a monitored tag keeps an entry the filter drops', () async {
    await TelescopeStore(c).monitor('watch-me');
    // let the recorder's state ttl pass, then make it read the state
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    (await client.get('/q')).expectStatus(200);
    await Telescope.flush();
    (await client.get('/q')).expectStatus(200);
    await Telescope.flush();
    List<StoredEntry> requests = await stored(c, EntryType.request);
    expect(requests, isNotEmpty, reason: 'monitored tag ignored');
  });

  test(
    'A2: a tag monitored through the dashboard POST keeps entries',
    () async {
      Map<String, String> form = <String, String>{
        'Content-Type': 'application/x-www-form-urlencoded',
        'Origin': client.baseUri.toString(),
      };
      (await client.post(
        '/telescope/monitoring',
        body: 'tag=watch-me&action=remove',
        headers: form,
      )).expectStatus(303);
      await TelescopeStore(c).clear();
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      (await client.get('/q')).expectStatus(200);
      expect(await stored(c, EntryType.request), isEmpty);
      (await client.post(
        '/telescope/monitoring',
        body: 'tag=watch-me',
        headers: form,
      )).expectStatus(303);
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      (await client.get('/q')).expectStatus(200);
      await Telescope.flush();
      (await client.get('/q')).expectStatus(200);
      expect(await stored(c, EntryType.request), isNotEmpty);
    },
  );

  test('B: query-string secrets in the stored uri', () async {
    await TelescopeStore(c).clear();
    (await client.get('/boom?token=SECRET1&password=SECRET2'))
        .expectStatus(500);
    await Telescope.flush();
    StoredEntry? e = (await TelescopeStore(c).list(EntryType.request))
        .firstOrNull;
    expect(e, isNotNull);
    expect('${e!.content['uri']}', isNot(contains('SECRET')));
  });

  test('C: a body of many small fields is not size-capped', () {
    Map<String, String> big = <String, String>{
      for (int i = 0; i < 50000; i++) 'k$i': 'v',
    };
    String stored = jsonEncode(
      Shaper(
        hiddenFields: <String>{},
        maxValueBytes: 16 * 1024,
        maxEntryBytes: 64 * 1024,
      ).shape(big),
    );
    expect(stored.length, lessThan(64 * 1024), reason: '${stored.length}');
  });
}
