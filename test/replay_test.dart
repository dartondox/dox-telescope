import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/commands.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/replay.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:test/test.dart';

import 'review2_test.dart' show FakeStderr;
import 'support.dart';

class _Router extends Router {
  /// what the last request had, unmasked
  static Map<String, Object?> last = <String, Object?>{};
  static bool broken = false;

  @override
  void register() {
    Route.get('things/{id}', see);
    Route.post('things/{id}', see);
    Route.post('go', go);
    Route.get('slow', slow);
  }

  Map<String, Object?> see(DoxRequest req, String id) {
    last = <String, Object?>{
      'id': id,
      'query': req.query,
      'body': req.body,
      'auth': req.header('authorization'),
      'host': req.header('host'),
      'x-a': req.header('x-a'),
    };
    if (broken) throw StateError('broken');
    return <String, Object?>{'ok': true};
  }

  DoxResponse go(DoxRequest req) =>
      DoxResponse('').statusCode(302).header('location', '/things/1');

  Future<String> slow(DoxRequest req) async {
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    return 'late';
  }
}

void main() {
  late DoxTestClient client;
  late HttpClient http;
  late Map<String, String> envBefore;
  FakeStderr errors = FakeStderr();
  String c = testConnection;

  setUpAll(() async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    Dox().isWebServer = true;
    await remakeTables(c);
    client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[_Router()],
        providers: <DoxProvider>[TelescopeProvider(testConfig(c))],
      ),
    );
    http = HttpClient();
  });

  tearDownAll(() async {
    http.close(force: true);
    await client.close();
    await Telescope.stop();
  });

  setUp(() async {
    envBefore = Env().env;
    Env().env = <String, String>{'APP_ENV': 'local'};
    _Router.broken = false;
    await TelescopeStore(c).clear();
  });

  tearDown(() {
    Env().env = envBefore;
    exitCode = 0;
  });

  /// send a request with the exact bytes, and give its entry
  Future<StoredEntry> record(
    String method,
    String target, {
    Map<String, String> headers = const <String, String>{},
    String? body,
  }) async {
    HttpClientRequest req = await http.openUrl(
      method,
      Uri.parse('${client.baseUri}$target'),
    );
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    if (body != null) {
      req.contentLength = utf8.encode(body).length;
      req.add(utf8.encode(body));
    }
    await (await req.close()).drain<void>();
    return (await stored(c, EntryType.request)).last;
  }

  /// the JSON that `dox replay` prints, or null when it fails
  Future<Map<String, dynamic>?> replay(List<String> args) async {
    List<String> out = <String>[];
    errors.lines.clear();
    await IOOverrides.runZoned(
      () => runZoned(
        () =>
            ReplayCommand(driver: SqlQueryBuilder().getDBDriver(c))
                .run(<String>['--base=${client.baseUri}', ...args]),
        zoneSpecification: ZoneSpecification(
          print: (Zone _, ZoneDelegate _, Zone _, String line) => out.add(line),
        ),
      ),
      stderr: () => errors,
    );
    if (exitCode != 0) {
      expect(out, isEmpty);
      return null;
    }
    return jsonDecode(out.single) as Map<String, dynamic>;
  }

  test('a JSON request goes again, with its query, body and headers', () async {
    _Router.broken = true;
    StoredEntry e = await record(
      'POST',
      '/things/a%2Fb?page=2&tags[]=x&q=a%20b',
      headers: <String, String>{
        'content-type': 'application/json',
        'x-a': 'one',
      },
      body: '{"n":5,"page":2,"list":[1,{"b":null}],"text":"é"}',
    );
    Map<String, Object?> first = _Router.last;
    _Router.last = <String, Object?>{};
    _Router.broken = false; // the bug is corrected
    Map<String, dynamic> out = (await replay(<String>[e.uuid]))!;
    expect(_Router.last, first);
    expect((_Router.last['body'] as Map<String, dynamic>)['page'], 2);
    expect(out['recorded']['status'], 500);
    expect(out['replay']['status'], 200);
    expect(out['replay']['body'], <String, Object?>{'ok': true});
    expect(out['same_status'], isFalse);
    // Telescope records the replay too
    expect(await stored(c, EntryType.request), hasLength(2));
  });

  test('a form with nested fields goes again', () async {
    StoredEntry e = await record(
      'POST',
      '/things/1',
      headers: <String, String>{
        'content-type': 'application/x-www-form-urlencoded',
      },
      body: 'a=1+2&tags[]=x&tags[]=y&items[0][name]=n%26m&user[city]=z',
    );
    Map<String, Object?> first = _Router.last;
    _Router.last = <String, Object?>{};
    await replay(<String>[e.uuid]);
    expect(_Router.last, first);
  });

  test('hidden values must be given or left out', () async {
    StoredEntry e = await record(
      'POST',
      '/things/1?token=q%261&page=1',
      headers: <String, String>{
        'content-type': 'application/json',
        'authorization': 'Bearer abc',
      },
      body: '{"user":{"password":"p=1","name":"n"}}',
    );
    Map<String, Object?> first = _Router.last;
    _Router.last = <String, Object?>{};
    expect(await replay(<String>[e.uuid]), isNull);
    expect(_Router.last, isEmpty, reason: 'nothing was sent');
    expect(
      () => RequestReplay.of(e.content),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError error) => error.message,
          'message',
          allOf(
            contains('--header="authorization: <value>"'),
            contains('--set="token=<value>"'),
            contains('--set="user.password=<value>"'),
          ),
        ),
      ),
    );

    exitCode = 0;
    Map<String, dynamic> out = (await replay(<String>[
      e.uuid,
      '--header=Authorization: Bearer abc',
      '--set=token=q&1',
      '--set=user.password=p=1',
    ]))!;
    expect(_Router.last, first);
    expect(jsonEncode(out), isNot(contains('p=1')));
    expect(jsonEncode(out), isNot(contains('q&1')));

    await replay(<String>[e.uuid, '--without-hidden']);
    expect(_Router.last['query'], <String, String>{'page': '1'});
    expect(_Router.last['body'], <String, Object?>{
      'user': <String, String>{'name': 'n'},
    });
    expect(_Router.last['auth'], isNull);

    // a name that is wrong
    expect(
      await replay(<String>[e.uuid, '--without-hidden', '--set=pasword=x']),
      isNull,
    );
  });

  test('a request that was not recorded in full is refused', () async {
    Map<String, String> json = <String, String>{
      'content-type': 'application/json',
    };
    Map<String, StoredEntry> entries = <String, StoredEntry>{
      '"a" was too long': await record(
        'POST',
        '/things/1',
        headers: json,
        body: jsonEncode(<String, String>{'a': 'x' * 20000}),
      ),
      '"a.': await record(
        'POST',
        '/things/1',
        headers: json,
        body: jsonEncode(<String, Object>{'a': List<int>.filled(60000, 7)}),
      ),
      'too l': await record(
        'POST',
        '/things/1',
        headers: json,
        body: jsonEncode(<String, int>{
          for (int i = 0; i < 12000; i++) 'field$i': i,
        }),
      ),
      'had another body': await record(
        'POST',
        '/things/1',
        headers: json,
        body: '[1,2]',
      ),
      'only a JSON object or a form': await record(
        'POST',
        '/things/1',
        headers: <String, String>{'content-type': 'text/plain'},
        body: 'hello',
      ),
      'a multipart request': await record(
        'POST',
        '/things/1',
        headers: <String, String>{
          'content-type': 'multipart/form-data; boundary=b',
        },
        body: '--b\r\ncontent-disposition: form-data; name="a"\r\n\r\n1\r\n--b--\r\n',
      ),
    };
    for (MapEntry<String, StoredEntry> e in entries.entries) {
      _Router.last = <String, Object?>{};
      exitCode = 0;
      expect(
        await replay(<String>[e.value.uuid, '--without-hidden']),
        isNull,
        reason: e.key,
      );
      expect(errors.lines.single, contains(e.key));
      expect(_Router.last, isEmpty, reason: e.key);
    }
  });

  test('an empty JSON object, a redirect and a slow answer', () async {
    StoredEntry empty = await record(
      'POST',
      '/things/1',
      headers: <String, String>{'content-type': 'application/json'},
      body: '{}',
    );
    expect((await replay(<String>[empty.uuid]))!['same_status'], isTrue);

    StoredEntry go = await record('POST', '/go');
    Map<String, dynamic> out = (await replay(<String>[go.uuid]))!;
    expect(out['replay']['status'], 302);
    expect(out['replay']['location'], '/things/1');

    StoredEntry slow = await record('GET', '/slow');
    expect(await replay(<String>[slow.uuid, '--timeout=1']), isNull);
  });

  test('bad arguments', () async {
    await TelescopeStore(c).insert(<IncomingEntry>[
      IncomingEntry(EntryType.log, <String, Object?>{'message': 'x'}),
    ]);
    StoredEntry log = (await stored(c, EntryType.log)).single;
    StoredEntry get = await record('GET', '/things/1');
    for (var (List<String> args, String error) in <(List<String>, String)>[
      (<String>[], 'Usage'),
      (<String>['none'], 'No Telescope entry'),
      (<String>[log.uuid], 'is not a request'),
      (<String>[get.uuid, get.uuid], 'Usage'),
      (<String>[get.uuid, '--timeout=0'], '--timeout'),
      (<String>[get.uuid, '--header=x'], '--header='),
      (<String>[get.uuid, '--header=bad name: x'], 'can not be sent'),
      (<String>[get.uuid, '--nope'], 'Unknown option'),
      (<String>[get.uuid, '--base=ftp://localhost'], '--base is'),
      // no server there
      (<String>[get.uuid, '--base=http://127.0.0.1:1'], 'failed'),
    ]) {
      exitCode = 0;
      expect(await replay(args), isNull, reason: '$args');
      expect(errors.lines.single, contains(error), reason: '$args');
    }
  });

  test('it does not run outside the local environments', () async {
    StoredEntry e = await record('GET', '/things/1');
    _Router.last = <String, Object?>{};
    Env().env = <String, String>{'APP_ENV': 'production'};
    expect(await replay(<String>[e.uuid]), isNull);
    expect(errors.lines.single, contains('APP_ENV'));
    expect(_Router.last, isEmpty);
  });

  test('the path never changes the host', () {
    Map<String, Object?> content(String uri) => <String, Object?>{
      'method': 'GET',
      'uri': uri,
      'headers': <String, String>{},
    };
    expect(
      RequestReplay.of(content('http://prod.example.com/a?b=1')).target,
      '/a?b=1',
    );
    expect(RequestReplay.of(content('//evil.com/x')).target, '//evil.com/x');
    expect(() => RequestReplay.of(content('@evil.com/x')), throwsArgumentError);
  });
}
