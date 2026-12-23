import 'dart:async';
import 'dart:math';

import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/dashboard/html.dart';
import 'package:dox_telescope/src/dashboard/views.dart';
import 'package:dox_telescope/src/search_query.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:test/test.dart';

import 'support.dart';

class AppRouter extends Router {
  @override
  void register() {
    Route.get('posts/{id}', postThenThrow);
    Route.get('n/{n}', one);
    Route.post('echo', echo);
    Route.get('big', big);
    Route.get('many/{n}', many);
    Route.get('echo/{v}', echoParam);
    Route.get('log', log);
    Route.get('dup', dup);
    Route.get('ignored/x', (DoxRequest req) => 'ignored');
  }

  Future<String> postThenThrow(DoxRequest req, String id) async {
    await QueryBuilder.table('items').where('id', id).get();
    await QueryBuilder.table('items').where('name', 'a').get();
    throw StateError('post $id failed');
  }

  Future<String> one(DoxRequest req, String n) async {
    await Future<void>.delayed(Duration(milliseconds: Random().nextInt(20)));
    await QueryBuilder.table('items').where('id', int.parse(n)).get();
    return 'ok $n';
  }

  Future<String> dup(DoxRequest req) async {
    await QueryBuilder.table('items').where('id', 1).get();
    await QueryBuilder.table('items').where('id', 2).get();
    return 'dup';
  }

  Map<String, dynamic> echo(DoxRequest req) => req.all();

  Future<String> many(DoxRequest req, String n) async {
    for (int i = 0; i < int.parse(n); i++) {
      await QueryBuilder.table('items').where('id', i).get();
    }
    return 'ok';
  }

  /// a query, then an answer far over `maxEntryBytes`
  Future<List<Map<String, Object>>> big(DoxRequest req) async {
    await QueryBuilder.table('items').where('id', 1).get();
    return <Map<String, Object>>[
      for (int i = 0; i < 2000; i++)
        <String, Object>{'id': i, 'name': 'item number $i of the big list'},
    ];
  }

  Future<String> echoParam(DoxRequest req, String v) async {
    await QueryBuilder.table('items').where('name', v).get();
    return v;
  }

  String log(DoxRequest req) {
    Logger.warn('hello <b>world</b>', <String, String>{'password': 'p'});
    Telescope.dump(<String, Object>{'a': 1, 'token': 't'});
    return 'logged';
  }
}

class _TaggedEntry extends TelescopeEntry {
  @override
  EntryType get type => EntryType.event;

  @override
  List<String> get tags => <String>['vip', 'tier:gold'];

  @override
  Map<String, Object?> toJson() => <String, Object?>{'summary': 'order'};
}

class _TypedEntry extends TelescopeEntry {
  final Map<String, String> map = <String, String>{'summary': 'typed'};

  @override
  EntryType get type => EntryType.event;

  @override
  Map<String, Object?> toJson() => map;
}

class _MapEntry extends TelescopeEntry {
  _MapEntry(this.map);

  final Map<Object?, Object?> map;

  @override
  EntryType get type => EntryType.event;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    for (MapEntry<Object?, Object?> e in map.entries) '${e.key}': e.value,
  };
}

Object? _deep(int n) =>
    n == 0 ? 'bottom' : <String, Object?>{'d': _deep(n - 1)};

/// no lone surrogate in [s]
bool _wellFormed(String s) {
  for (int i = 0; i < s.length; i++) {
    int c = s.codeUnitAt(i);
    if (c >= 0xD800 && c <= 0xDBFF) {
      if (i + 1 >= s.length) return false;
      int d = s.codeUnitAt(i + 1);
      if (d < 0xDC00 || d > 0xDFFF) return false;
      i++;
    } else if (c >= 0xDC00 && c <= 0xDFFF) {
      return false;
    }
  }
  return true;
}

void main() {
  late DoxTestClient client;
  String c = testConnection;

  setUpAll(() async {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    // like a real server: entries outside a batch are kept too
    Dox().isWebServer = true;
    await remakeTables(c);
    DBDriver db = SqlQueryBuilder().getDBDriver();
    await db.execute('CREATE TABLE items (id INTEGER, name TEXT)');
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
              ignorePaths: <String>['/ignored'],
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

  setUp(() => TelescopeStore(c).clear());

  test('a request, its two queries and its exception share a batch', () async {
    (await client.get('/posts/7')).expectStatus(500);
    List<StoredEntry> requests = await stored(c, EntryType.request);
    expect(requests, hasLength(1));
    StoredEntry req = requests.single;
    expect(req.content['method'], 'GET');
    expect(req.content['uri'], '/posts/7');
    expect(req.content['route'], '/posts/{id}');
    expect(req.content['status'], 500);
    expect(req.content['ip'], '127.0.0.1');
    expect(req.content['duration'], isA<num>());

    List<StoredEntry> queries = await stored(c, EntryType.query);
    expect(queries, hasLength(2));
    expect(
      queries.map((StoredEntry q) => q.batchId),
      everyElement(req.batchId),
    );
    expect(queries.first.content['sql'], contains('items'));
    expect(queries.first.content['connection'], 'sqlite');
    expect(
      (queries.first.content['bindings'] as Map<dynamic, dynamic>).values,
      contains('7'),
    );

    List<StoredEntry> errors = await stored(c, EntryType.exception);
    expect(errors, hasLength(1));
    expect(errors.single.batchId, req.batchId);
    expect(errors.single.content['class'], 'StateError');
    expect(errors.single.content['message'], contains('post 7 failed'));
    expect(errors.single.content['trace'], contains('telescope_http_test'));

    // the detail page lists them
    TestResponse page = await client.get('/telescope/requests/${req.uuid}');
    page.expectStatus(200);
    expect(page.body, contains(tabLabel('Queries', 2)));
    expect(page.body, contains(tabLabel('Exceptions', 1)));
    expect(page.body, contains('post 7 failed'));
    expect(page.body, isNot(contains('duplicate')));
  });

  test('the same SQL twice in a request is marked duplicate', () async {
    (await client.get('/dup')).expectStatus(200);
    StoredEntry req = (await stored(c, EntryType.request)).single;
    TestResponse page = await client.get('/telescope/requests/${req.uuid}');
    // the list of the same batch marks both runs
    String related = page.body.substring(page.body.indexOf('Same batch'));
    expect(RegExp('duplicate').allMatches(related), hasLength(2));
    // the trace groups them and names the N+1
    expect(page.body, contains('<span class="cnt">×2</span>'));
    expect(page.body, contains('The same query ran <strong>2 times</strong>'));
  });

  test('concurrent requests keep their own batch', () async {
    await Future.wait(<Future<TestResponse>>[
      for (int i = 0; i < 30; i++) client.get('/n/$i'),
    ]);
    List<StoredEntry> requests = await stored(c, EntryType.request);
    List<StoredEntry> queries = await stored(c, EntryType.query);
    expect(requests, hasLength(30));
    expect(queries, hasLength(30));
    Map<String, String> pathOfBatch = <String, String>{
      for (StoredEntry r in requests) r.batchId: '${r.content['uri']}',
    };
    expect(pathOfBatch, hasLength(30));
    for (StoredEntry q in queries) {
      Object? n =
          (q.content['bindings'] as Map<dynamic, dynamic>).values.single;
      expect(pathOfBatch[q.batchId], '/n/$n');
    }
  });

  for (var (String body, String type) in <(String, String)>[
    ('{"a":', 'application/json'),
    ('a=1&b=%ZZ', 'application/x-www-form-urlencoded'),
  ]) {
    test(
      'a body that is not valid ($type): the entry keeps the query',
      () async {
        // 400 from dox_core 3.3, 200 before
        TestResponse res = await client.post(
          '/echo?q=1&token=t',
          body: body,
          headers: <String, String>{'content-type': type},
        );
        expect(res.status, anyOf(200, 400));
        StoredEntry req = (await stored(c, EntryType.request)).single;
        expect(req.content['payload'], <String, Object?>{
          'q': '1',
          'token': '********',
        });
        expect(req.content['status'], res.status);
        if (type == 'application/json') {
          expect('${req.content}', contains('its body is not valid JSON'));
        }
        // the recorder makes no error of its own
        expect(await stored(c, EntryType.exception), isEmpty);
      },
    );
  }

  test('secrets are hidden before they are stored', () async {
    (await client.post(
      '/echo',
      body: <String, Object>{
        'name': 'ann',
        'password': 'hunter2',
        'password_confirmation': 'hunter2',
        'nested': <String, String>{'token': 'abc', 'Secret': 's'},
      },
      headers: <String, String>{
        'Authorization': 'Bearer xyz',
        'Cookie': 'sid=1',
        'X-CSRF-TOKEN': 'csrf',
      },
    )).expectStatus(200);
    StoredEntry req = (await stored(c, EntryType.request)).single;
    Map<dynamic, dynamic> payload =
        req.content['payload'] as Map<dynamic, dynamic>;
    expect(payload['name'], 'ann');
    expect(payload['password'], '********');
    expect(payload['password_confirmation'], '********');
    expect(payload['nested'], <String, String>{
      'token': '********',
      'Secret': '********',
    });
    Map<dynamic, dynamic> headers =
        req.content['headers'] as Map<dynamic, dynamic>;
    expect(headers['authorization'], '********');
    expect(headers['cookie'], '********');
    expect(headers['x-csrf-token'], '********');
    // the answer echoes the input: hidden too
    expect(
      (req.content['response'] as Map<dynamic, dynamic>)['password'],
      '********',
    );
    String text = (await TelescopeStore(c).find(req.uuid))!.content.toString();
    expect(text, isNot(contains('hunter2')));
    expect(text, isNot(contains('xyz')));
  });

  test('the dashboard escapes every value', () async {
    const String evil = '<script>alert(1)</script>';
    (await client.get(
      '/echo/${Uri.encodeComponent(evil)}',
      headers: <String, String>{'X-Evil': evil},
    )).expectStatus(200);
    StoredEntry req = (await stored(c, EntryType.request)).single;
    expect((req.content['headers'] as Map<dynamic, dynamic>)['x-evil'], evil);
    expect(req.content['response'], evil);
    StoredEntry query = (await stored(c, EntryType.query)).single;
    expect(
      (query.content['bindings'] as Map<dynamic, dynamic>).values.single,
      evil,
    );

    for (String path in <String>[
      '/telescope/requests',
      '/telescope/requests/${req.uuid}',
      '/telescope/queries',
      '/telescope/queries/${query.uuid}',
      '/telescope/requests?tag=${Uri.encodeQueryComponent(evil)}',
    ]) {
      TestResponse page = await client.get(path);
      page.expectStatus(200);
      expect(page.body, isNot(contains('<script')), reason: path);
      expect(
        page.header('content-security-policy'),
        contains("default-src 'none'"),
      );
    }
    TestResponse detail = await client.get('/telescope/requests/${req.uuid}');
    expect(detail.body, contains('&lt;script&gt;alert(1)&lt;/script&gt;'));
  });

  test('every page escapes every field of every type', () async {
    // a quote that would end an attribute, and a tag
    const String evil = 'x"onmouseover=alert(1) <script>alert(1)</script>';
    const List<String> keys = <String>[
      'summary',
      'method',
      'uri',
      'route',
      'controller_action',
      'status',
      'duration',
      'ip',
      'user',
      'memory',
      'isolate',
      'connection',
      'sql',
      'time',
      'class',
      'message',
      'place',
      'trace',
      'level',
      'context',
      'source',
      'dump',
      'name',
      'job_id',
      'queue',
      'attempts',
      'tries',
      'delay',
      'error',
      'batch_id',
      'total_jobs',
      'failed_jobs',
      'expression',
      'outcome',
      'type',
      'key',
      'value',
      'expiration',
      'ability',
      'result',
      'url',
      'response_size',
      'subject',
      'from',
      'to',
      'cc',
      'bcc',
      'message_id',
      'text',
      'html',
      'notification',
      'channel',
      'notifiable',
      'model',
      'action',
      'command',
      'changes',
    ];
    Map<String, Object?> content() => <String, Object?>{
      for (String k in keys) k: evil,
      'headers': <String, Object?>{evil: evil},
      'response_headers': <String, Object?>{evil: evil},
      'payload': <String, Object?>{
        evil: <Object?>[evil, 1, true, null],
      },
      'session': <String, Object?>{evil: evil},
      'response': evil,
      'bindings': <String, Object?>{evil: evil},
      'data': <String, Object?>{evil: evil},
    };
    TelescopeStore store = TelescopeStore(c);
    List<IncomingEntry> entries = <IncomingEntry>[
      for (EntryType type in EntryType.values)
        IncomingEntry(
          type,
          content(),
          tags: <String>[evil],
          familyHash: evil,
          batchId: 'b-$evil',
        ),
    ];
    await store.insert(entries);
    await store.monitor(evil);
    List<String> paths = <String>[
      '/telescope/monitoring',
      for (IncomingEntry e in entries) ...<String>[
        '/telescope/${e.type.slug}',
        '/telescope/${e.type.slug}?live=1',
        '/telescope/${e.type.slug}?tag=${Uri.encodeQueryComponent(evil)}',
        '/telescope/${e.type.slug}/${e.uuid}',
      ],
    ];
    for (String path in paths) {
      TestResponse page = await client.get(path);
      page.expectStatus(200);
      expect(page.body, isNot(contains('<script')), reason: path);
      expect(page.body, isNot(contains('"onmouseover')), reason: path);
      expect(page.body, contains('&quot;onmouseover'), reason: path);
    }
    await store.unmonitor(evil);
  });

  group('search', () {
    late TelescopeStore store;
    late IncomingEntry boom;
    late IncomingEntry sql;

    Future<List<String>> found(
      EntryType type,
      String search, {
      String tag = '',
    }) async => <String>[
      for (StoredEntry e in await store.list(type, search: search, tag: tag))
        e.uuid,
    ];

    setUp(() async {
      store = TelescopeStore(c);
      boom = IncomingEntry(
        EntryType.request,
        <String, Object?>{
          'method': 'GET',
          'uri': '/tel/boom?run=1',
          'status': 500,
          'payload': <String, Object?>{'password': '********', 'note': 'Grüße'},
        },
        tags: <String>['status:500', 'Auth:12'],
      );
      IncomingEntry ok = IncomingEntry(
        EntryType.request,
        <String, Object?>{'method': 'POST', 'uri': '/login', 'status': 200},
        tags: <String>['status:200'],
      );
      sql = IncomingEntry(EntryType.query, <String, Object?>{
        'sql': 'SELECT * FROM "users" WHERE "email" = @p0',
        'connection': 'main',
      });
      await store.insert(<IncomingEntry>[
        boom,
        ok,
        sql,
        for (String v in <String>['a%b', 'a_b', 'axb', 'a!b'])
          IncomingEntry(EntryType.cache, <String, Object?>{'key': v}),
      ]);
    });

    test('finds a text in any field, in any case', () async {
      expect(await found(EntryType.request, '/tel/boom'), <String>[boom.uuid]);
      expect(await found(EntryType.request, 'TEL/BOOM'), <String>[boom.uuid]);
      expect(await found(EntryType.request, 'grüße'), <String>[boom.uuid]);
      expect(await found(EntryType.query, '"users"'), <String>[sql.uuid]);
      expect(await found(EntryType.query, 'from "USERS"'), <String>[sql.uuid]);
      expect(await found(EntryType.query, 'MAIN'), <String>[sql.uuid]);
      // only the entries of the type
      expect(await found(EntryType.query, '/tel/boom'), isEmpty);
    });

    test(
      'finds a part of a tag, and an exact tag filter still works',
      () async {
        // a word finds the value of a tag, not its key
        expect(await found(EntryType.request, 'AUTH'), isEmpty);
        expect(await found(EntryType.request, 'status:5*'), <String>[
          boom.uuid,
        ]);
        expect(await found(EntryType.request, '', tag: 'status:500'), <String>[
          boom.uuid,
        ]);
        expect(await found(EntryType.request, '', tag: 'status:50'), isEmpty);
        expect(
          await found(EntryType.request, 'boom', tag: 'status:200'),
          isEmpty,
        );
      },
    );

    test('every word must match', () async {
      expect(await found(EntryType.request, 'boom 500'), <String>[boom.uuid]);
      expect(await found(EntryType.request, 'boom login'), isEmpty);
      // `status` is the key of a field and of a tag: no match
      expect(await store.count(EntryType.request, search: 'status'), 0);
      expect(await store.count(EntryType.request, search: '200'), 1);
    });

    test('% and _ match only themselves', () async {
      Future<List<Object?>> keys(String s) async => <Object?>[
        for (StoredEntry e in await store.list(EntryType.cache, search: s))
          e.content['key'],
      ];
      expect(await keys('a%b'), <String>['a%b']);
      expect(await keys('a_b'), <String>['a_b']);
      expect(await keys('a!b'), <String>['a!b']);
      expect(await keys('%'), <String>['a%b']);
    });

    test(
      'a secret is masked before it is stored, so it is not found',
      () async {
        (await client.post(
          '/echo',
          body: <String, String>{'password': 'hunter2', 'name': 'echo-me'},
          headers: <String, String>{'content-type': 'application/json'},
        )).expectStatus(200);
        await Telescope.flush();
        expect(await found(EntryType.request, 'echo-me'), hasLength(1));
        expect(await found(EntryType.request, 'hunter2'), isEmpty);
        TestResponse page = await client.get('/telescope/requests?q=hunter2');
        expect(page.body, contains('No requests match'));
        // the mask itself finds the entry, and shows only the mask
        expect(await found(EntryType.request, '********'), contains(boom.uuid));
      },
    );

    test('the page echoes the search escaped, and keeps it in links', () async {
      const String evil = '<script>"onmouseover=x';
      // the search drops quotes (they group words); the tag keeps them
      TestResponse page = await client.get(
        '/telescope/requests?q=${Uri.encodeQueryComponent("<script>&'x")}'
        '&tag=${Uri.encodeQueryComponent(evil)}&live=1',
      );
      page.expectStatus(200);
      expect(page.body, isNot(contains('<script')));
      expect(page.body, isNot(contains('"onmouseover')));
      expect(page.body, contains('value="&lt;script&gt;&amp;&#39;x"'));
      expect(page.body, contains('value="&lt;script&gt;&quot;onmouseover=x"'));
      expect(page.body, contains('No requests match'));
      expect(page.body, contains('q=%3Cscript%3E%26%27x'));
      expect(page.body, contains('tag=%3Cscript%3E%22onmouseover%3Dx'));
      TestResponse hit = await client.get('/telescope/requests?q=boom');
      expect(hit.body, contains('<strong>1</strong> match'));
      expect(hit.body, contains('/tel/boom?run=1'));
      expect(hit.body, isNot(contains('/login')));
      // paging keeps the search and the live switch
      String body = Views('/telescope', live: true).list(
        EntryType.request,
        <StoredEntry>[],
        tag: evil,
        search: evil,
        page: 2,
        hasMore: true,
        families: const <String, int>{},
      );
      expect(body, isNot(contains('<script')));
      expect(body, isNot(contains('"onmouseover')));
      expect(
        body,
        contains(
          '/telescope/requests?q=%3Cscript%3E%22onmouseover%3Dx'
          '&amp;tag=%3Cscript%3E%22onmouseover%3Dx&amp;page=3&amp;live=1',
        ),
      );
    });

    test(
      'key:value terms match a field, by its real key or an alias',
      () async {
        expect(await found(EntryType.request, 'method:get'), <String>[
          boom.uuid,
        ]);
        expect(await found(EntryType.request, 'path:/tel/'), <String>[
          boom.uuid,
        ]);
        expect(await found(EntryType.request, 'uri:BOOM'), <String>[boom.uuid]);
        expect(
          await found(EntryType.request, 'method:get,path:/tel/,status:500'),
          <String>[boom.uuid],
        );
        expect(
          await found(EntryType.request, 'method:get status:200'),
          isEmpty,
        );
        // in quotes, \\" is a quote
        expect(await found(EntryType.query, 'sql:"from \\"users\\""'), <String>[
          sql.uuid,
        ]);
        expect(await found(EntryType.query, 'connection:main'), <String>[
          sql.uuid,
        ]);
        expect(await found(EntryType.query, 'sql:users'), <String>[sql.uuid]);
        // a nested key
        expect(await found(EntryType.request, 'payload.note:grüße'), <String>[
          boom.uuid,
        ]);
        // a boolean
        expect(await found(EntryType.query, 'slow:true'), isEmpty);
        // an unknown key finds nothing; a field the type does not have too
        expect(await found(EntryType.request, 'nokey:500'), isEmpty);
      },
    );

    test('a number matches whole, or by its start with *', () async {
      expect(await found(EntryType.request, 'status:500'), <String>[boom.uuid]);
      expect(await found(EntryType.request, 'status:5'), isEmpty);
      expect(await found(EntryType.request, 'status:50'), isEmpty);
      expect(await found(EntryType.request, 'status:5*'), <String>[boom.uuid]);
      expect(await store.count(EntryType.request, search: 'status:*'), 0);
    });

    test(
      'a key:value term also matches a tag, exact or by its start',
      () async {
        expect(await found(EntryType.request, 'auth:12'), <String>[boom.uuid]);
        expect(await found(EntryType.request, 'auth:1'), isEmpty);
        expect(await found(EntryType.request, 'auth:1*'), <String>[boom.uuid]);
      },
    );

    test('a minus excludes', () async {
      expect(await found(EntryType.request, '-status:500'), hasLength(1));
      expect(
        await found(EntryType.request, '-status:500'),
        isNot(contains(boom.uuid)),
      );
      expect(await found(EntryType.request, '-boom'), hasLength(1));
      expect(await found(EntryType.request, 'boom -grüße'), isEmpty);
    });

    test('hostile input is literal and safe', () async {
      for (String s in <String>[
        "'; drop table telescope_entries; --",
        'key\'x:1',
        'a"b:c',
        'status:%',
        'status:_00',
        'path:%tel%',
        '<script>',
        'x.\$y:1',
        r'headers.a\b:1',
      ]) {
        expect(await found(EntryType.request, s), isEmpty, reason: s);
      }
      expect(await store.count(EntryType.request), 2);
      // a URL is a word, not a field
      expect(await found(EntryType.request, 'https://x'), isEmpty);
    });

    test('a long search drops what does not fit', () {
      expect(SearchQuery.parse('a' * 1000).terms, isEmpty);
      expect(
        SearchQuery.parse(List<String>.filled(20, 'w').join(' ')).terms,
        hasLength(SearchQuery.maxTerms),
      );
    });
  });

  group('theme', () {
    test('each choice sets the cookie, and the page follows it', () async {
      for (String theme in <String>['light', 'dark']) {
        TestResponse res = await client.get(
          '/telescope/theme/$theme?back=${Uri.encodeQueryComponent('/telescope/queries?q=a b')}',
        );
        res.expectStatus(303);
        expect(res.header('location'), '/telescope/queries?q=a b');
        String cookie = '${res.header('set-cookie')}';
        expect(cookie, contains('telescope_theme=$theme; Max-Age=31536000'));
        expect(cookie, contains('Path=/telescope'));
        expect(cookie, contains('SameSite=Lax'));
        expect(cookie, contains('HttpOnly'));
        expect(cookie, isNot(contains('Secure')));
        TestResponse page = await client.get(
          '/telescope/requests',
          headers: <String, String>{'Cookie': 'telescope_theme=$theme'},
        );
        expect(page.body, contains('<html lang="en" data-theme="$theme">'));
        expect(
          page.body,
          contains('<meta name="color-scheme" content="$theme">'),
        );
        expect(page.body, contains('aria-current="true"><svg'));
      }
      // nothing touched the database
      expect(await stored(c, EntryType.request), isEmpty);
    });

    test('system and a bad value clear the cookie', () async {
      for (String theme in <String>['system', 'blue', '%3Cscript%3E']) {
        TestResponse res = await client.get('/telescope/theme/$theme');
        res.expectStatus(303);
        expect(
          res.header('set-cookie'),
          contains('telescope_theme=; Max-Age=0'),
        );
      }
      TestResponse page = await client.get(
        '/telescope/requests',
        headers: <String, String>{
          'Cookie': 'telescope_theme="><script>alert(1)</script>',
        },
      );
      expect(page.body, contains('<html lang="en">'));
      expect(page.body, isNot(contains('<script')));
    });

    test('back never leaves the dashboard', () async {
      for (String back in <String>[
        'https://evil.example/x',
        '//evil.example/x',
        '/other',
        '',
      ]) {
        TestResponse res = await client.get(
          '/telescope/theme/dark?back=${Uri.encodeQueryComponent(back)}',
        );
        expect(res.header('location'), '/telescope/requests', reason: back);
      }
    });

    test('the theme links come back to the page, escaped', () async {
      TestResponse page = await client.get(
        '/telescope/requests?q=${Uri.encodeQueryComponent('<b>"x')}',
      );
      expect(
        page.body,
        contains(
          'href="/telescope/theme/dark?back=%2Ftelescope%2Frequests%3Fq%3D%253Cb%253E%2522x"',
        ),
      );
    });
  });

  test('the page of a request shows its timeline', () async {
    (await client.get('/posts/7')).expectStatus(500);
    await Telescope.flush();
    StoredEntry req = (await stored(c, EntryType.request)).single;
    expect(req.startUs, isA<int>());
    expect(req.content.containsKey('start_us'), isFalse);
    expect(req.durationUs, isA<int>());
    TestResponse page = await client.get('/telescope/requests/${req.uuid}');
    String body = page.body;
    expect(body, contains('id="timeline"'));
    List<RegExpMatch> rows = RegExp(
      r'class="tr-row d\d r-[0-9a-f]+[^"]*" for="sel-[0-9a-f]+"[^>]*>.*?'
      r'<code class="op">([a-zA-Z]+)[^<]*</code>.*?'
      r'<span class="tr-track">(?:<span class="tr-(?:bar|dia)[^"]*" style="left:([0-9.]+)%)',
    ).allMatches(body).toList();
    Map<String, String> kinds = <String, String>{
      'GET': 'requests',
      'SELECT': 'queries',
      'error': 'exceptions',
      'log': 'logs',
    };
    List<String> types = <String>[
      for (RegExpMatch m in rows) kinds[m.group(1)!] ?? m.group(1)!,
    ];
    expect(types.first, 'requests');
    expect(types.where((String t) => t == 'queries'), hasLength(2));
    expect(types, contains('exceptions'));
    expect(types, contains('logs'));
    // each row opens its pane on this page, not the entry page
    expect(body, contains('Open full entry'));
    // the queries come before the exception, and the offsets grow
    expect(
      types.indexOf('exceptions'),
      greaterThan(types.lastIndexOf('queries')),
    );
    List<double> lefts = <double>[
      for (RegExpMatch m in rows) double.parse(m.group(2)!),
    ];
    for (int i = 1; i < lefts.length; i++) {
      expect(lefts[i], greaterThanOrEqualTo(lefts[i - 1]));
      expect(lefts[i], lessThanOrEqualTo(100));
    }
    // a query page links to the timeline of its request
    StoredEntry q = (await stored(c, EntryType.query)).first;
    TestResponse qp = await client.get('/telescope/queries/${q.uuid}');
    expect(qp.body, contains('/telescope/requests/${req.uuid}#timeline'));
    expect(qp.body, isNot(contains('id="timeline"')));
  });

  group('review 8', () {
    test('M1: a NUL in a key or a value never breaks a search', () async {
      // the hook path: a NUL in a payload value and in a key
      (await client.post(
        '/echo',
        body: <String, Object>{'email': 'nul\u0000x', 'k\u0000ey': 'v'},
        headers: <String, String>{'content-type': 'application/json'},
      )).expectStatus(200);
      await Telescope.flush();
      TelescopeStore store = TelescopeStore(c);
      // rows written before the fix: a NUL escape already in the JSON,
      // next to an escaped backslash that must stay as it is
      await store.insert(<IncomingEntry>[
        IncomingEntry(EntryType.request, <String, Object?>{
          'status': 500,
          'payload': <String, Object?>{
            'a': 'x\u0000\u0000y',
            'b\u0000': r'\u0000 is text',
          },
        }),
      ]);
      for (String q in <String>['status:500', 'status:200', 'payload.a:x']) {
        TestResponse page = await client.get(
          '/telescope/requests?q=${Uri.encodeQueryComponent(q)}',
        );
        page.expectStatus(200);
        expect(page.body, isNot(contains('search failed')), reason: q);
      }
      expect(await store.count(EntryType.request, search: 'status:500'), 1);
      expect(await store.count(EntryType.request, search: 'status:200'), 1);
      // the hook stored no NUL at all
      StoredEntry echo = (await store.list(
        EntryType.request,
        search: 'status:200',
      )).single;
      String raw = '${echo.content}';
      expect(raw, isNot(contains('\u0000')));
      expect(raw, contains('nul�x'));
      expect(raw, contains('k�ey'));
    });

    test('L3: a typed map from toJson is stored and stays as it was', () async {
      _TypedEntry entry = _TypedEntry();
      Telescope.runInBatch(() => Telescope.record(entry));
      await Telescope.flush();
      StoredEntry e = (await stored(c, EntryType.event)).single;
      expect(e.content['summary'], 'typed');
      expect(e.startUs, isA<int>());
      expect(entry.map.keys, <String>['summary']);
    });

    test('L4: the request starts before its first query', () async {
      (await client.get('/posts/7')).expectStatus(500);
      await Telescope.flush();
      StoredEntry req = (await stored(c, EntryType.request)).single;
      List<StoredEntry> queries = await stored(c, EntryType.query);
      int start = req.startUs!;
      for (StoredEntry q in queries) {
        expect(start, lessThanOrEqualTo(q.startUs!));
        expect(start + (req.durationUs!), greaterThanOrEqualTo(q.startUs!));
      }
    });

    test('L6: a list index in a field key works on every database', () async {
      TelescopeStore store = TelescopeStore(c);
      await store.insert(<IncomingEntry>[
        IncomingEntry(EntryType.request, <String, Object?>{
          'payload': <String, Object?>{
            'items': <Object?>[
              <String, Object?>{'id': 5},
              <String, Object?>{'id': 7},
            ],
            'null': 'nullkey',
          },
        }),
      ]);
      expect(
        await store.count(EntryType.request, search: 'payload.items.0.id:5'),
        1,
      );
      expect(
        await store.count(EntryType.request, search: 'payload.items.1.id:7'),
        1,
      );
      expect(
        await store.count(EntryType.request, search: 'payload.items.0.id:7'),
        0,
      );
      expect(
        await store.count(EntryType.request, search: 'payload.null:nullkey'),
        1,
      );
      expect(
        TelescopeStore.jsonPath(<String>['items', '0', 'id']),
        r'$."items"[0]."id"',
      );
      expect(TelescopeStore.pgPath(<String>['a', 'null']), '{"a","null"}');
    });

    test('L7: a quoted word with a colon stays one word', () async {
      SearchQuery q = SearchQuery.parse(
        '"status:500" path:"/a:b" url:https://x',
      );
      expect(q.terms[0].key, isNull);
      expect(q.terms[0].value, 'status:500');
      expect(q.toString(), '"status:500" path:"/a:b" url:"https://x"');
      SearchQuery again = SearchQuery.parse(q.toString());
      expect(
        '${again.terms.map((SearchTerm t) => '${t.key}|${t.value}')}',
        '${q.terms.map((SearchTerm t) => '${t.key}|${t.value}')}',
      );
      await TelescopeStore(c).insert(<IncomingEntry>[
        IncomingEntry(EntryType.request, <String, Object?>{
          'status': 200,
          'note': 'status:500',
        }),
      ]);
      TestResponse page = await client.get(
        '/telescope/requests?q=${Uri.encodeQueryComponent('"status:500"')}',
      );
      expect(page.body, contains('<strong>1</strong> match'));
      expect(page.body, contains('value="&quot;status:500&quot;"'));
    });

    test('L8: * is a prefix for text fields too', () async {
      TelescopeStore store = TelescopeStore(c);
      await store.insert(<IncomingEntry>[
        IncomingEntry(EntryType.request, <String, Object?>{'method': 'GET'}),
      ]);
      expect(await store.count(EntryType.request, search: 'method:ge*'), 1);
      expect(await store.count(EntryType.request, search: 'method:et*'), 0);
      expect(await store.count(EntryType.request, search: 'method:et'), 1);
    });

    test('L10: back with a control character goes to the list', () async {
      for (String path in <String>[
        '/telescope/theme/dark?back=/telescope/%0d%0aX:1',
        '/telescope/theme/light?back=/telescope/a%00b',
      ]) {
        TestResponse res = await client.get(path);
        res.expectStatus(303);
        expect(res.header('location'), '/telescope/requests');
      }
      expect(await stored(c, EntryType.exception), isEmpty);
    });

    test('M1b: a database error shows a plain failed state', () async {
      // a row that is no JSON at all: every JSON function refuses it
      await QueryBuilder.table('telescope_entries')
          .withConnection(c)
          .insertMany(<Map<String, dynamic>>[
            <String, dynamic>{
              'uuid': 'broken0000000000000000000000000a',
              'batch_id': 'b',
              'type': 'requests',
              'content': 'not json',
              'created_at': DateTime.now().toUtc(),
            },
          ]);
      TestResponse page = await client.get('/telescope/requests?q=status:500');
      page.expectStatus(200);
      expect(page.body, contains('The search failed'));
      expect(page.body, isNot(matches(RegExp(r'\w+Exception[(:]'))));
      expect(page.body, isNot(contains('SELECT')));
      expect(page.body, isNot(contains('json')));
    });

    test('M2: a cut entry keeps its times and its timeline', () async {
      (await client.get('/big')).expectStatus(200);
      await Telescope.flush();
      StoredEntry req = (await stored(c, EntryType.request)).single;
      expect(req.startUs, isA<int>());
      expect(req.content.containsKey('start_us'), isFalse);
      expect(req.durationUs, isA<int>());
      TestResponse page = await client.get('/telescope/requests/${req.uuid}');
      expect(page.body, contains('id="timeline"'));
      expect(page.body, contains('class="tr-row d0 r-'));
    });
  });

  group('back to the list', () {
    test('a list carries its address to the entry, which links back', () async {
      (await client.get('/posts/7')).expectStatus(500);
      await Telescope.flush();
      StoredEntry req = (await stored(c, EntryType.request)).single;
      String list = '/telescope/requests?q=path:/posts&live=1&page=1';
      TestResponse page = await client.get(list);
      String from = Uri.encodeQueryComponent(list);
      expect(page.body, contains('/telescope/requests/${req.uuid}?from=$from'));
      TestResponse detail = await client.get(
        '/telescope/requests/${req.uuid}?from=$from',
      );
      String back = Html.esc(list);
      expect(detail.body, contains('<a class="back" href="$back"'));
      expect(detail.body, contains('Back to requests'));
      // the type name still goes to the plain list
      expect(
        detail.body,
        contains('<a href="/telescope/requests">Requests</a>'),
      );
      // chips, the full entry and the related rows keep `from`
      expect(
        detail.body,
        contains(Html.esc('?tl=queries&from=$from#timeline')),
      );
      expect(detail.body, contains(Html.esc('?from=$from')));
      expect(detail.body, contains('Open full entry'));
      StoredEntry q = (await stored(c, EntryType.query)).first;
      expect(
        detail.body,
        contains(Html.esc('/telescope/queries/${q.uuid}?from=$from')),
      );
      // and the other entry keeps it too: its trace link and its back link
      TestResponse qp = await client.get(
        '/telescope/queries/${q.uuid}?from=$from',
      );
      expect(
        qp.body,
        contains(
          Html.esc('/telescope/requests/${req.uuid}?from=$from#timeline'),
        ),
      );
      expect(qp.body, contains('<a class="back" href="$back"'));
      // the label names the list it goes to, not the type of this page
      expect(qp.body, contains('<span>Back to requests</span>'));
      expect(qp.body, contains('<a href="/telescope/queries">Queries</a>'));
      // selecting a span is a radio: the page has no span link that
      // would add a history entry, only the deep link of each pane
      expect(
        detail.body,
        contains('<input type="radio" class="sel" name="span"'),
      );
      expect(detail.body, isNot(contains('<a class="tr-row')));
    });

    test('a bad from falls back to the plain list, escaped', () async {
      (await client.get('/n/1')).expectStatus(200);
      await Telescope.flush();
      StoredEntry req = (await stored(c, EntryType.request)).single;
      for (String bad in <String>[
        'https://evil.example/telescope/requests',
        '//evil.example/telescope/requests',
        '/telescope/requests\r\nX:1',
        '/telescope/requests?\u0000',
        '/telescope/requests?q=${'a' * 3000}',
        '/other/requests',
        'javascript:alert(1)',
      ]) {
        TestResponse page = await client.get(
          '/telescope/requests/${req.uuid}?from=${Uri.encodeQueryComponent(bad)}',
        );
        page.expectStatus(200);
        expect(
          page.body,
          contains('<a class="back" href="/telescope/requests"'),
          reason: bad,
        );
        // never a link target, and never carried on to other pages
        expect(page.body, isNot(contains('href="https://evil')), reason: bad);
        expect(page.body, isNot(contains('href="//evil')), reason: bad);
        expect(page.body, isNot(contains('href="javascript:')), reason: bad);
        expect(
          page.body,
          isNot(matches(RegExp(r'href="[^"]*[?&](amp;)?from='))),
          reason: bad,
        );
      }
      const String evil = '/telescope/requests?q="><script>alert(1)</script>';
      TestResponse page = await client.get(
        '/telescope/requests/${req.uuid}?from=${Uri.encodeQueryComponent(evil)}',
      );
      expect(page.body, isNot(contains('<script')));
      expect(page.body, contains('<a class="back" href="${Html.esc(evil)}"'));
    });

    test('process memory says what it is', () async {
      (await client.get('/n/1')).expectStatus(200);
      await Telescope.flush();
      StoredEntry req = (await stored(c, EntryType.request)).single;
      TestResponse page = await client.get('/telescope/requests/${req.uuid}');
      expect(page.body, contains('<dt>Process memory</dt>'));
      expect(page.body, contains('not of this request'));
      expect(page.body, isNot(contains('<dt>Memory</dt>')));
    });
  });

  group('review 9', () {
    test('M1: text no JSON type takes never breaks a field search', () async {
      for (String body in <String>[
        r'{"a":"\ud800x","b":"y"}',
        r'{"\udc00k":"v"}',
        r'{"c":"x\udbff"}',
        r'{"n":"nul\u0000"}',
      ]) {
        (await client.post(
          '/echo',
          body: body,
          headers: <String, String>{'content-type': 'application/json'},
        )).expectStatus(200);
      }
      // a deep value and a huge number come through too
      Telescope.runInBatch(
        () => Telescope.record(
          _MapEntry(<Object?, Object?>{
            'deep': _deep(40),
            'nan': double.nan,
            'inf': double.infinity,
            1: 'one',
            '1': 'one again',
          }),
        ),
      );
      await Telescope.flush();
      TelescopeStore store = TelescopeStore(c);
      expect(await store.count(EntryType.request, search: 'method:post'), 4);
      expect(await store.count(EntryType.request, search: 'payload.b:y'), 1);
      expect(await store.count(EntryType.event, search: 'nan:nan'), 1);
      TestResponse page = await client.get(
        '/telescope/requests?q=${Uri.encodeQueryComponent('method:post')}',
      );
      expect(page.body, isNot(contains('search failed')));
      expect(page.body, contains('<strong>4</strong> matches'));
      // the stored text is well formed: a lone surrogate became U+FFFD
      for (StoredEntry e in await store.list(EntryType.request)) {
        String text = '${e.content}';
        expect(_wellFormed(text), isTrue, reason: text);
      }
    });

    test('L8: a back or from address outside ASCII falls back', () async {
      for (String back in <String>[
        '/telescope/%C3%A9',
        '/telescope/requests?q=%E2%9C%93x',
      ]) {
        TestResponse res = await client.get(
          '/telescope/theme/dark?back=${Uri.encodeQueryComponent(Uri.decodeComponent(back))}',
        );
        res.expectStatus(303);
        expect(res.header('location'), '/telescope/requests', reason: back);
      }
      (await client.get('/n/1')).expectStatus(200);
      await Telescope.flush();
      StoredEntry req = (await stored(c, EntryType.request)).single;
      TestResponse page = await client.get(
        '/telescope/requests/${req.uuid}?from=${Uri.encodeQueryComponent('/telescope/é')}',
      );
      expect(page.body, contains('<a class="back" href="/telescope/requests"'));
    });

    test('M1c: a list that fails with no search says so', () {
      String body = Views('/telescope').list(
        EntryType.request,
        <StoredEntry>[],
        tag: '',
        failed: true,
        page: 1,
        hasMore: false,
        families: const <String, int>{},
      );
      expect(body, contains('The list could not be loaded'));
      expect(body, isNot(contains('search failed')));
    });

    test('M2: a batch over the row cap still has its trace', () async {
      (await client.get('/many/1100')).expectStatus(200);
      await Telescope.flush();
      StoredEntry req = (await stored(c, EntryType.request)).single;
      TestResponse page = await client.get('/telescope/requests/${req.uuid}');
      expect(page.body, contains('id="timeline"'));
      expect(page.body, contains('class="tr-row d0 r-'));
      expect(page.body, matches(RegExp(r'of 11\d\d entries')));
      expect(page.body, contains('totals cover the shown'));
    });
  });

  group('review 12', () {
    test('a from that is no list falls back', () async {
      (await client.get('/n/1')).expectStatus(200);
      await Telescope.flush();
      StoredEntry req = (await stored(c, EntryType.request)).single;
      for (String from in <String>[
        '/telescope/theme/dark',
        '/telescope/monitoring',
        '/telescope/requests/${req.uuid}',
        '/telescope/nothing',
      ]) {
        TestResponse page = await client.get(
          '/telescope/requests/${req.uuid}?from=${Uri.encodeQueryComponent(from)}',
        );
        expect(
          page.body,
          contains('<a class="back" href="/telescope/requests"'),
          reason: from,
        );
      }
      TestResponse ok = await client.get(
        '/telescope/requests/${req.uuid}?from=${Uri.encodeQueryComponent('/telescope/queries?q=x')}',
      );
      expect(ok.body, contains('<span>Back to queries</span>'));
    });
  });

  group('review 11', () {
    test('L5: a NUL in the search does not break it', () async {
      for (String q in <String>['x\u0000y', 'status:\u0000', 'a\ud800']) {
        TestResponse page = await client.get(
          '/telescope/requests?q=${Uri.encodeQueryComponent(q)}',
        );
        page.expectStatus(200);
        expect(page.body, isNot(contains('search failed')), reason: q);
      }
    });

    test('L2: any from gives a page, never a 5xx', () async {
      (await client.get('/n/1')).expectStatus(200);
      await Telescope.flush();
      StoredEntry req = (await stored(c, EntryType.request)).single;
      Random r = Random(5);
      List<String> froms = <String>[
        '/telescope/../x',
        '/telescope/./requests',
        '/telescope/%2E%2E/x',
        '/telescope/..%2Fx',
        '/telescope/requests/../../etc',
        '/telescope//requests',
        '/telescope/%2F%2Fevil',
        for (int i = 0; i < 300; i++)
          '/telescope/${String.fromCharCodes(<int>[for (int k = 0; k < 1 + r.nextInt(30); k++) 0x20 + r.nextInt(95)])}',
      ];
      for (String from in froms) {
        TestResponse page = await client.get(
          '/telescope/requests/${req.uuid}?from=${Uri.encodeQueryComponent(from)}',
        );
        expect(page.status, lessThan(500), reason: from);
      }
      TestResponse dots = await client.get(
        '/telescope/requests/${req.uuid}?from=${Uri.encodeQueryComponent('/telescope/../x')}',
      );
      expect(dots.body, contains('<a class="back" href="/telescope/requests"'));
    });

    test('M1: a word matches values only, tags included', () async {
      (await client.get('/n/1')).expectStatus(200);
      (await client.get('/posts/7')).expectStatus(500);
      Telescope.runInBatch(() => Telescope.record(_TaggedEntry()));
      await Telescope.flush();
      TelescopeStore store = TelescopeStore(c);
      // every request has a `status:NNN` tag: its key does not count
      expect(await store.count(EntryType.request, search: 'status'), 0);
      expect(await store.count(EntryType.request, search: '-status'), 2);
      expect(await store.count(EntryType.request, search: '500'), 1);
      // the value of a tag counts, also a tag with no key
      expect(await store.count(EntryType.event, search: 'vip'), 1);
      expect(await store.count(EntryType.event, search: 'gold'), 1);
      expect(await store.count(EntryType.event, search: 'tier'), 0);
      // a field term still reads the tag
      expect(await store.count(EntryType.request, search: 'status:500'), 1);
    });
  });

  group('review 10', () {
    test(
      'L4: the root is found past 50 dispatches and 1,000 entries',
      () async {
        TelescopeStore store = TelescopeStore(c);
        List<IncomingEntry> rows = <IncomingEntry>[
          for (int i = 0; i < 60; i++)
            IncomingEntry(
              EntryType.job,
              <String, Object?>{'name': 'Send', 'status': 'pending'},
              batchId: 'big',
              times: <String, Object?>{'start_us': 1000 + i},
            ),
          for (int i = 0; i < 1100; i++)
            IncomingEntry(
              EntryType.query,
              <String, Object?>{'sql': 'select $i'},
              batchId: 'big',
              times: <String, Object?>{'start_us': 2000 + i, 'duration_us': 1},
            ),
          IncomingEntry(
            EntryType.request,
            <String, Object?>{'method': 'GET', 'uri': '/big', 'status': 200},
            batchId: 'big',
            times: <String, Object?>{'start_us': 900, 'duration_us': 9000},
          ),
          IncomingEntry(EntryType.exception, <String, Object?>{
            'class': 'E',
            'message': 'late',
          }, batchId: 'big'),
          IncomingEntry(
            EntryType.httpClient,
            <String, Object?>{'method': 'GET', 'url': 'u', 'status': 503},
            batchId: 'big',
            tags: <String>['status:503'],
          ),
        ];
        await store.insert(rows);
        StoredEntry query = (await store.list(
          EntryType.query,
          perPage: 1,
        )).single;
        var (List<StoredEntry> batch, int total) = await store.batchOf(query);
        expect(total, 1163);
        expect(
          batch.where(
            (StoredEntry e) =>
                e.type == EntryType.exception || e.type == EntryType.httpClient,
          ),
          hasLength(2),
        );
        expect(
          batch.where((StoredEntry e) => e.type == EntryType.request),
          hasLength(1),
        );
      },
    );

    test(
      'L5: an id with a control character or a lone surrogate is hashed',
      () async {
        for (String id in <String>[
          'a\u0000b',
          'tab\there',
          'x\ud800',
          'ok_id',
        ]) {
          String fit = fitId(id);
          expect(fit == id, id == 'ok_id', reason: id);
          expect(fit.length, lessThanOrEqualTo(idLength));
        }
        TelescopeStore store = TelescopeStore(c);
        await store.insert(<IncomingEntry>[
          IncomingEntry(
            EntryType.log,
            <String, Object?>{'message': 'odd ids'},
            batchId: 'b\u0000x',
            familyHash: 'f\u0001',
          ),
        ]);
        expect(await store.count(EntryType.log, search: 'odd ids'), 1);
      },
    );

    test('M1: a word matches values, not times or key names', () async {
      TelescopeStore store = TelescopeStore(c);
      await store.insert(<IncomingEntry>[
        for (int i = 0; i < 5; i++)
          IncomingEntry(
            EntryType.query,
            <String, Object?>{'sql': 'select $i', 'time': 1.5},
            times: <String, Object?>{
              'start_us': 1797046942037242 + i,
              'duration_us': 1500,
            },
          ),
        IncomingEntry(EntryType.query, <String, Object?>{
          'sql': 'select 42 from dual',
          'time': 2,
        }),
        IncomingEntry(EntryType.request, <String, Object?>{
          'method': 'GET',
          'uri': '/a',
          'status': 200,
        }),
        IncomingEntry(EntryType.request, <String, Object?>{
          'method': 'GET',
          'uri': '/status/page',
          'status': 200,
        }),
        IncomingEntry(EntryType.request, <String, Object?>{
          'method': 'GET',
          'uri': '/de',
          'status': 200,
          'payload': <String, Object?>{'name': 'Über'},
        }),
      ]);
      // 42 is in one value only, not in a stored time
      expect(await store.count(EntryType.query, search: '42'), 1);
      // "status" is a key of every request, a value of one
      expect(await store.count(EntryType.request, search: 'status'), 1);
      expect(await store.count(EntryType.request, search: 'method'), 0);
      // a value still matches, and the case of any letter folds
      expect(await store.count(EntryType.request, search: 'GET'), 3);
      expect(await store.count(EntryType.request, search: 'über'), 1);
      expect(await store.count(EntryType.request, search: 'ÜBER'), 1);
      // the times are columns, as int, on every driver
      List<StoredEntry> rows = await store.list(
        EntryType.query,
        search: 'select',
      );
      StoredEntry timed = rows.firstWhere(
        (StoredEntry e) => e.content['sql'] == 'select 0',
      );
      expect(timed.startUs, 1797046942037242);
      expect(timed.durationUs, 1500);
      expect(timed.content.containsKey('start_us'), isFalse);
    });
  });

  test('Telescope does not record itself, nor ignored paths', () async {
    (await client.get('/ignored/x')).expectStatus(200);
    (await client.get('/telescope/requests')).expectStatus(200);
    (await client.get('/telescope/queries')).expectStatus(200);
    await Telescope.flush();
    expect(await stored(c, EntryType.request), isEmpty);
    expect(await stored(c, EntryType.query), isEmpty);
  });

  test('logs and dumps', () async {
    (await client.get('/log')).expectStatus(200);
    List<StoredEntry> requests = await stored(c, EntryType.request);
    StoredEntry log = (await stored(c, EntryType.log)).single;
    expect(log.batchId, requests.single.batchId);
    expect(log.content['level'], 'warn');
    expect(log.content['message'], 'hello <b>world</b>');
    expect(log.content['context'], <String, String>{'password': '********'});
    StoredEntry dump = (await stored(c, EntryType.dump)).single;
    expect(dump.content['dump'], <String, Object>{'a': 1, 'token': '********'});
    TestResponse page = await client.get('/telescope/logs/${log.uuid}');
    expect(page.body, contains('hello &lt;b&gt;world&lt;/b&gt;'));
  });

  test('exceptions of the same place are counted', () async {
    for (int i = 0; i < 3; i++) {
      (await client.get('/posts/$i')).expectStatus(500);
    }
    List<StoredEntry> errors = await stored(c, EntryType.exception);
    expect(errors.map((StoredEntry e) => e.familyHash).toSet(), hasLength(1));
    TestResponse list = await client.get('/telescope/exceptions');
    expect(list.body, contains('3 times'));
    TestResponse detail = await client.get(
      '/telescope/exceptions/${errors.first.uuid}',
    );
    expect(detail.body, contains('3 times'));
    expect(detail.body, contains(tabLabel('Requests', 1)));
  });

  test('tags: auto tags and the tag search', () async {
    (await client.get('/n/1')).expectStatus(200);
    (await client.get('/posts/1')).expectStatus(500);
    StoredEntry bad = (await stored(
      c,
      EntryType.request,
    )).firstWhere((StoredEntry e) => e.content['status'] == 500);
    expect(await TelescopeStore(c).tagsOf(bad.uuid), contains('status:500'));
    List<StoredEntry> found = await TelescopeStore(c)
        .list(EntryType.request, tag: 'status:500');
    expect(found.map((StoredEntry e) => e.uuid), <String>[bad.uuid]);
    TestResponse page = await client.get('/telescope/requests?tag=status:500');
    expect(page.body, contains('/posts/1'));
    expect(page.body, isNot(contains('/n/1')));
  });

  test('POST actions need the same site', () async {
    (await client.get('/n/1')).expectStatus(200);
    await Telescope.flush();
    Map<String, String> form = <String, String>{
      'Content-Type': 'application/x-www-form-urlencoded',
    };
    String origin = client.baseUri.toString();
    (await client.post('/telescope/clear', headers: form)).expectStatus(403);
    (await client.post(
      '/telescope/clear',
      headers: <String, String>{...form, 'Origin': 'https://evil.example'},
    )).expectStatus(403);
    expect(await stored(c, EntryType.request), hasLength(1));
    // a GET never changes data
    (await client.get('/telescope/clear')).expectStatus(404);
    (await client.post(
      '/telescope/clear',
      headers: <String, String>{...form, 'Origin': origin},
    )).expectStatus(303);
    expect(await stored(c, EntryType.request), isEmpty);
  });

  test('pause stops the recording, on every isolate', () async {
    Map<String, String> headers = <String, String>{
      'Content-Type': 'application/x-www-form-urlencoded',
      'Origin': client.baseUri.toString(),
    };
    (await client.post(
      '/telescope/pause',
      body: 'paused=1',
      headers: headers,
    )).expectStatus(303);
    expect((await TelescopeStore(c).state()).$1, isTrue);
    TestResponse page = await client.get('/telescope/requests');
    expect(page.body, contains('Resume recording'));
    // the recorder reads the switch again after its state ttl
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    await Telescope.flush();
    (await client.get('/n/1')).expectStatus(200);
    expect(await stored(c, EntryType.request), isEmpty);
    (await client.post(
      '/telescope/pause',
      body: 'paused=0',
      headers: headers,
    )).expectStatus(303);
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    await Telescope.flush();
    (await client.get('/n/2')).expectStatus(200);
    expect(await stored(c, EntryType.request), hasLength(1));
  });

  test('monitored tags', () async {
    Map<String, String> headers = <String, String>{
      'Content-Type': 'application/x-www-form-urlencoded',
      'Origin': client.baseUri.toString(),
    };
    (await client.post(
      '/telescope/monitoring',
      body: 'tag=${Uri.encodeQueryComponent('<b>x</b>')}',
      headers: headers,
    )).expectStatus(303);
    expect((await TelescopeStore(c).state()).$2, <String>{'<b>x</b>'});
    TestResponse page = await client.get('/telescope/monitoring');
    expect(page.body, contains('&lt;b&gt;x&lt;/b&gt;'));
    (await client.post(
      '/telescope/monitoring',
      body: 'tag=${Uri.encodeQueryComponent('<b>x</b>')}&action=remove',
      headers: headers,
    )).expectStatus(303);
    expect((await TelescopeStore(c).state()).$2, isEmpty);
  });

  test('the default connection gets no entry', () async {
    (await client.get('/n/1')).expectStatus(200);
    expect(await stored(c, EntryType.request), hasLength(1));
    DBDriver main = SqlQueryBuilder().getDBDriver();
    await expectLater(
      main.query('SELECT * FROM telescope_entries'),
      throwsA(anything),
    );
  });
}
