import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/commands.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/replay.dart';
import 'package:dox_telescope/src/search_query.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/telescope.dart' show maskUrlText;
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
    Route.get('big', big);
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

  List<int> big(DoxRequest req) => List<int>.filled(60000, 7);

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
        http2: true,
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
  Future<Map<String, dynamic>?> replay(
    List<String> args, {
    bool base = true,
  }) async {
    List<String> out = <String>[];
    errors.lines.clear();
    await IOOverrides.runZoned(
      () => runZoned(
        () =>
            ReplayCommand(driver: SqlQueryBuilder().getDBDriver(c))
                .run(<String>[if (base) '--base=${client.baseUri}', ...args]),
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
      'too large to record in full': await record(
        'POST',
        '/things/1',
        headers: json,
        body: jsonEncode(<String, Object>{'a': List<int>.filled(60000, 7)}),
      ),
      'is too large to record': await record(
        'POST',
        '/things/1',
        headers: json,
        body: jsonEncode(<String, int>{
          for (int i = 0; i < 12000; i++) 'field$i': i,
        }),
      ),
      'body is not an object': await record(
        'POST',
        '/things/1',
        headers: json,
        body: '[1,2]',
      ),
      'not JSON or a form': await record(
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

    // an answer that is too large to record is no reason to refuse
    StoredEntry big = await record('GET', '/big');
    expect((await replay(<String>[big.uuid]))!['same_status'], isTrue);

    StoredEntry slow = await record('GET', '/slow');
    int before = (await stored(c, EntryType.request)).length;
    expect(await replay(<String>[slow.uuid, '--timeout=1']), isNull);
    // the server still ends that request: its entry must not come in a later
    // test
    for (int i = 0; i < 100; i++) {
      if ((await stored(c, EntryType.request)).length == before + 1) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('no entry of the request that had a timeout');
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
      (<String>[get.uuid, '-Hx: S3'], 'Unknown option "-Hx"'),
      (<String>[get.uuid, '--base=ftp://localhost'], '--base is'),
      (<String>[get.uuid, '--base=http://u:p@localhost'], '--base is'),
      // no server there
      (<String>[get.uuid, '--base=http://127.0.0.1:1'], 'failed'),
    ]) {
      exitCode = 0;
      expect(await replay(args), isNull, reason: '$args');
      expect(errors.lines.single, contains(error), reason: '$args');
    }
  });

  /// the entry of a POST with a JSON [body] to [target]
  Future<StoredEntry> post(String target, String body, {bool form = false}) =>
      record(
        'POST',
        target,
        headers: <String, String>{
          'content-type': form
              ? 'application/x-www-form-urlencoded'
              : 'application/json',
        },
        body: body,
      );

  test('the query and the body stay apart', () async {
    for (var (String target, String body, bool form)
        in <(String, String, bool)>[
          // the same field and value in both
          ('/things/1?page=2', '{"page":"2","n":1}', false),
          ('/things/1?page=2', 'page=2&n=1', true),
          ('/things/1?a[b]=1', '{"a":{"b":"1"},"n":1}', false),
          // a URL field, which the payload masks and the uri does not
          (
            '/things/1?url=https%3A%2F%2Fx.com%2F%3Ftoken%3Dabc',
            '{"n":1}',
            false,
          ),
          // a URL and an @ in the query
          ('/things/1?next=https://c&email=a@b.com', '{"n":1}', false),
        ]) {
      StoredEntry e = await post(target, body, form: form);
      Map<String, Object?> first = _Router.last;
      _Router.last = <String, Object?>{};
      expect(await replay(<String>[e.uuid]), isNotNull, reason: target);
      expect(_Router.last['query'], first['query'], reason: target);
      expect(_Router.last['body'], first['body'], reason: target);
    }
    // each one is hidden, with its own value
    StoredEntry e = await post('/things/1?token=q', '{"token":"b","n":1}');
    await replay(<String>[e.uuid, '--set=token=b', '--set=query.token=q']);
    expect(_Router.last['query'], <String, String>{'token': 'q'});
    expect(_Router.last['body'], <String, Object?>{'token': 'b', 'n': 1});
  });

  test('a URL that is hidden in part is a hidden value', () async {
    StoredEntry e = await post(
      '/things/1',
      '{"callback_url":"https://x.com/cb?token=abc&a=1"}',
    );
    expect(await replay(<String>[e.uuid]), isNull);
    expect(errors.lines.single, contains('--set="callback_url=<value>"'));
    exitCode = 0;
    String url = 'https://x.com/cb?token=abc&a=1';
    await replay(<String>[e.uuid, '--set=callback_url=$url']);
    expect(_Router.last['body'], <String, String>{'callback_url': url});
    // user info in a URL of the query
    e = await record('GET', '/things/1?next=https://u:p@x.com/a&b=1');
    expect(e.content['uri'], '/things/1?next=https://********@x.com/a&b=1');
    expect(await replay(<String>[e.uuid]), isNull);
    expect(errors.lines.single, contains('--set="next=<value>"'));
  });

  test('a loss that leaves no mark in the payload is refused', () async {
    for (var (String body, bool form, String error) in <(String, bool, String)>[
      ('{"a":{"url":"https://u:p@x.com/d#part"}}', false, 'URL in "a.url"'),
      ('tags=a&tags=b&n=1', true, 'more than one time'),
      ('[]', false, 'not an object'),
      ('42', false, 'not an object'),
      (r'{"a":"x\u0000y"}', false, 'can not be stored'),
      (r'{"x\u0000y":1}', false, 'can not be stored'),
      ('{"n":1e400}', false, 'too large for JSON'),
    ]) {
      StoredEntry e = await post('/things/1', body, form: form);
      _Router.last = <String, Object?>{};
      exitCode = 0;
      expect(await replay(<String>[e.uuid]), isNull, reason: body);
      expect(errors.lines.single, contains(error), reason: body);
      expect(_Router.last, isEmpty, reason: body);
    }
  });

  test('a URL whose record is not the real one is refused', () async {
    for (String target in <String>[
      '/things/1?https://u:p@x.com/a',
      '/things/1?a=1&https://u:p@x.com/a?b=1',
      // the mask took a part of the next field too
      '/things/1?next=https://c:80&email=a@b.com',
      // the second mask of the record changes more than the first
      '/things/1?token=https://x/cb&cb=http://c:80&user=a@b.com&page=2',
    ]) {
      StoredEntry e = await record('GET', target);
      _Router.last = <String, Object?>{};
      exitCode = 0;
      expect(
        await replay(<String>[e.uuid, '--without-hidden']),
        isNull,
        reason: target,
      );
      expect(errors.lines.single, contains('a part of its URL'));
      expect(_Router.last, isEmpty, reason: target);
    }
  });

  test('a changed header or query name is refused', () async {
    late StoredEntry e;
    for (String name in <String>['referer', 'content-location', 'url']) {
      e = await record(
        'GET',
        '/things/1',
        headers: <String, String>{name: 'http://u:p@h/x'},
      );
      exitCode = 0;
      expect(await replay(<String>[e.uuid]), isNull, reason: name);
      expect(errors.lines.single, contains('header "$name"'));
    }
    exitCode = 0;
    e = await post('/things/1?%00a=1', '{"b":1}');
    expect(await replay(<String>[e.uuid]), isNull);
    expect(errors.lines.single, contains('can not be stored'));
    exitCode = 0;
    e = await record('GET', '/things/1?token&a=1');
    Object? first = _Router.last['query'];
    await replay(<String>[e.uuid, '--set=token=']);
    expect(_Router.last['query'], first);
  });

  test('a user name and a password after a & stay hidden', () {
    expect(
      maskUrlText('/a?url=https://me&co:s3cret@db.host/x'),
      isNot(contains('s3cret')),
    );
    expect(
      maskUrlText('/a?url=https://a.com&proxy=bob:pw1@10.0.0.1'),
      isNot(contains('pw1')),
    );
    expect(
      maskUrlText('/a?url=https://a.com&proxy=bob%3Apw1@10.0.0.1'),
      isNot(contains('pw1')),
    );
    String plain = '/a?next=https://a.com&email=b@c.com';
    expect(maskUrlText(plain), plain);
  });

  test('a secret with a separator is hidden, and given as a whole', () async {
    for (String part in <String>['url=https://u:p;ss@x.com/a', 'token=p;ss']) {
      StoredEntry e = await record('GET', '/things/1?$part&x=1');
      expect(e.content['uri'], isNot(contains('ss')), reason: part);
      Object? first = _Router.last['query'];
      await replay(<String>[e.uuid, '--set=$part']);
      expect(_Router.last['query'], first, reason: part);
    }
    StoredEntry e = await record('GET', '/things/1?url=https://u:p&ss@x.com/a');
    expect(e.content['uri'], isNot(contains('ss')));
  });

  test('an HTTP/2 body with no length is refused, no body is not', () async {
    Future<StoredEntry> curl(List<String> args, {String? body}) async {
      Process p = await Process.start('curl', <String>[
        '-s',
        '--http2-prior-knowledge',
        ...args,
        '${client.baseUri}/things/1',
      ]);
      if (body != null) p.stdin.write(body);
      await p.stdin.close();
      await p.stdout.drain<void>();
      expect(await p.exitCode, 0);
      return (await stored(c, EntryType.request)).last;
    }

    for (List<String> type in <List<String>>[
      <String>['-H', 'content-type: text/plain'],
      <String>[],
    ]) {
      StoredEntry e = await curl(<String>[
        ...<String>['-X', 'POST', '-T', '-'],
        ...type,
      ], body: 'hello');
      exitCode = 0;
      expect(await replay(<String>[e.uuid]), isNull, reason: '$type');
      expect(errors.lines.single, contains('not JSON or a form'));
    }
    exitCode = 0;
    StoredEntry get = await curl(<String>[]);
    expect((await replay(<String>[get.uuid]))!['same_status'], isTrue);
  });

  test('the search does not find the note, and the note is small', () async {
    await post('/things/1?page=1', '{"n":1}');
    TelescopeStore store = TelescopeStore(c);
    for (var (String word, int count) in <(String, int)>[
      ('query_only', 0),
      ('page', 1), // it is in the uri
    ]) {
      List<StoredEntry> found = await store.list(
        EntryType.request,
        query: SearchQuery.parse(word),
      );
      expect(found, hasLength(count), reason: word);
    }
    StoredEntry e = await post(
      '/things/1',
      jsonEncode(<String, Object>{
        'rows': <Object>[
          for (int i = 0; i < 1000; i++) <String, Object?>{'token': null},
        ],
      }),
    );
    expect('${e.content['_replay']}'.length, lessThan(100));
    expect(await replay(<String>[e.uuid, '--without-hidden']), isNull);
    expect(errors.lines.single, contains('too many fields'));
  });

  test('--set keeps the type of a JSON value', () async {
    StoredEntry e = await post('/things/1', '{"token":123,"secret":"1"}');
    await replay(<String>[e.uuid, '--set=token=123', '--set=secret=1']);
    expect(_Router.last['body'], <String, Object?>{
      'token': 123,
      'secret': '1',
    });
    expect(
      await replay(<String>[e.uuid, '--set=token=S3 CRET', '--set=secret=1']),
      isNull,
    );
    expect(errors.lines.single, isNot(contains('S3')));
  });

  test('the parts of a query stay in their place', () {
    String target(String uri, Map<String, String> values) => RequestReplay.of(
      <String, Object?>{
        'method': 'GET',
        'uri': uri,
        'headers': <String, String>{},
        '_replay': '{"body":"none"}',
      },
      values: values,
      withoutHidden: true,
    ).target;
    String h = Telescope.hidden;
    expect(
      target('/a?a=1;token=$h&c=3', <String, String>{'a': '1;token=x'}),
      '/a?a=1%3Btoken%3Dx&c=3',
    );
    expect(target('/a?token=$h&c=3', <String, String>{}), '/a?c=3');
    expect(target('/a?token=$h', <String, String>{}), '/a');
    expect(
      target('/a?password[]=$h&password[]=$h', <String, String>{
        'password': '1',
        'query.password': '2',
      }),
      '/a?password[]=1&password[]=2',
    );
  });

  test('no error shows a secret', () async {
    // a server that closes each connection with no answer
    ServerSocket server = await ServerSocket.bind('127.0.0.1', 0);
    server.listen((Socket s) => s.listen((_) => s.destroy(), onError: (_) {}));
    StoredEntry e = await record('GET', '/things/1?token=x');
    expect(
      await replay(<String>[
        e.uuid,
        '--set=token=S3CRET',
        '--base=http://127.0.0.1:${server.port}',
      ]),
      isNull,
    );
    await server.close();
    expect(errors.lines.single, contains('failed'));
    expect(errors.lines.single, isNot(contains('S3CRET')));
    exitCode = 0;
    expect(
      await replay(<String>[
        e.uuid,
        '--without-hidden',
        '--header=authorization: Bearer S3CRET…',
      ]),
      isNull,
    );
    expect(errors.lines.single, contains('can not be sent'));
    expect(errors.lines.single, isNot(contains('S3CRET')));
  });

  test('with no --base it goes to localhost on APP_PORT', () async {
    StoredEntry e = await record('GET', '/things/1');
    for (String key in <String>['APP_PORT', 'PORT']) {
      Env().env = <String, String>{
        'APP_ENV': 'local',
        key: '${client.baseUri.port}',
      };
      Map<String, dynamic> out = (await replay(<String>[e.uuid], base: false))!;
      expect(out['request']['base'], 'http://localhost:${client.baseUri.port}');
      expect(out['replay']['status'], 200);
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
      '_replay': '{"body":"none"}',
    };
    expect(
      RequestReplay.of(content('http://prod.example.com/a?b=1')).target,
      '/a?b=1',
    );
    expect(RequestReplay.of(content('//evil.com/x')).target, '//evil.com/x');
    expect(() => RequestReplay.of(content('@evil.com/x')), throwsArgumentError);
  });
}
