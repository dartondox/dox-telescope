import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/recorder.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/telescope.dart'
    show maskUrlText, startTelescopeWith;
import 'package:test/test.dart';

import 'support.dart';

class Tagged extends TelescopeEntry {
  Tagged(this.n, this.list, [this.text = '']);

  final int n;
  final List<String> list;
  final String text;

  @override
  EntryType get type => EntryType.event;

  @override
  List<String> get tags => list;

  @override
  Map<String, Object?> toJson() => <String, Object?>{'n': n, 'text': text};
}

void main() {
  setUpAll(() {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    Dox().isWebServer = true;
  });

  tearDown(Telescope.stop);

  for (String c in connections) {
    group('$c |', () {
      setUp(() => remakeTables(c));

      test('1: a NUL in a tag or in the content loses nothing', () async {
        startTelescopeWith(
          testConfig(c, watchers: <Watcher>[EventWatcher()]),
          TelescopeStore(c),
        );
        Telescope.record(Tagged(1, <String>['good1']));
        Telescope.record(Tagged(2, <String>['bad\u0000tag'], 'nul \u0000 in'));
        Telescope.record(Tagged(3, <String>['good3']));
        await Telescope.flush();
        TelescopeStore store = TelescopeStore(c);
        List<StoredEntry> rows = await store.list(EntryType.event);
        expect(rows, hasLength(3));
        Map<Object?, List<String>> tags = <Object?, List<String>>{
          for (StoredEntry r in rows)
            r.content['n']: await store.tagsOf(r.uuid),
        };
        expect(tags, <Object?, List<String>>{
          3: <String>['good3'],
          2: <String>['badtag'],
          1: <String>['good1'],
        });
        expect(await store.list(EntryType.event, tag: 'good1'), hasLength(1));
        expect(
          rows
              .firstWhere((StoredEntry r) => r.content['n'] == 2)
              .content['text'],
          // a NUL is stored as U+FFFD, so Postgres jsonb can read the row
          'nul \uFFFD in',
        );
      });

      test('2: no tables: two writes for the chunk, not one per row', () async {
        await TelescopeTables.down(Schema(SqlQueryBuilder().getDBDriver(c)));
        TelescopeStore store = TelescopeStore(c);
        await expectLater(
          store.insert(<IncomingEntry>[
            for (int i = 0; i < 150; i++)
              IncomingEntry(EntryType.log, <String, Object?>{'i': i}),
          ]),
          throwsA(isA<TelescopeWriteError>()),
        );
        expect(store.writes, lessThanOrEqualTo(2));
      });

      test(
        '4: a long monitored tag matches after a reload, and is found',
        () async {
          String long = 'm' * 300;
          TelescopeStore store = TelescopeStore(c);
          startTelescopeWith(
            testConfig(
              c,
              watchers: <Watcher>[EventWatcher()],
              filter: TelescopeConfig.onlyProblems,
            ),
            store,
          );
          await store.monitor(long);
          // a second recorder reads the state from the table
          Recorder other = Recorder(
            testConfig(c, filter: TelescopeConfig.onlyProblems),
            store,
          );
          other.add(IncomingEntry(EntryType.log, <String, Object?>{}));
          await other.flush();
          other.cancel();
          IncomingEntry probe = IncomingEntry(
            EntryType.event,
            <String, Object?>{},
            tags: <String>[fitTag(long)],
          );
          expect(other.passes(probe), isTrue);
          // through Telescope: the tag is cut once, when it comes in
          Telescope.record(Tagged(1, <String>[long]));
          await Telescope.flush();
          await Future<void>.delayed(const Duration(milliseconds: 2100));
          Telescope.record(Tagged(2, <String>[long]));
          await Telescope.flush();
          List<StoredEntry> found = await store.list(
            EntryType.event,
            tag: fitTag(long),
          );
          expect(found, isNotEmpty);
        },
      );
    });
  }

  test('5: on MySQL, tags that differ only in case are two tags', () async {
    if (env['MYSQL_PORT'] == null) return;
    await remakeTables('mysql');
    TelescopeStore store = TelescopeStore('mysql');
    await store.monitor('Auth:A');
    await store.monitor('auth:a');
    expect((await store.state()).$2, <String>{'Auth:A', 'auth:a'});
  });

  test('3: the odd shapes of a URL', () {
    startTelescopeWith(
      testConfig('telescope', watchers: <Watcher>[]),
      TelescopeStore('telescope'),
    );
    Map<String, String> cases = <String, String>{
      '//user:SECRET@host.com/p': '//host.com/p',
      'https://u:SE@CRET@host.com/p': 'https://********',
      'see https://u:SECRET@host.com/ x': 'see https://********',
      '/x?a=1&amp;token=S': '/x?a=1&amp;token=********',
      '/x?+token=S': '/x?+token=********',
      '/x?a=1;token=S&b=2': '/x?a=1;token=********&b=2',
      r'https://host.com\@evil/?token=S': 'https://********',
      'Conference Room A': 'Conference Room A',
      'Tokyo: Shibuya': 'Tokyo: Shibuya',
    };
    cases.forEach((String text, String want) {
      expect(maskUrlText(text), want, reason: text);
      expect(maskUrlText(text), isNot(contains('SECRET')), reason: text);
    });
  });
}
