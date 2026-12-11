import 'dart:convert';

import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/shaper.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/telescope.dart'
    show hideHeaders, maskUrlText, startTelescopeWith;
import 'package:test/test.dart';

import 'support.dart';

class LongIds extends TelescopeEntry {
  LongIds(this.text);

  final String text;

  @override
  EntryType get type => EntryType.event;

  // a sha1 is 40 characters
  @override
  String? get familyHash => 'a' * 40;

  @override
  List<String> get tags => <String>['${'t' * 250}😀😀😀', '🚀 launch'];

  @override
  Map<String, Object?> toJson() => <String, Object?>{'text': text};
}

class Pet extends Model<Pet> {
  @override
  String get tableName => 'pets';

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{'name': 'rex'};
}

/// an object of its own, like a RequestFile
class Upload {
  @override
  String toString() => 'upload';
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

      test('A1: long ids, long tags, emoji and content at the cap are '
          'stored', () async {
        startTelescopeWith(
          testConfig(c, watchers: <Watcher>[EventWatcher()]),
          TelescopeStore(c),
        );
        String uuid = '123e4567-e89b-12d3-a456-426614174000';
        // the cap: 64 KB of 4-byte characters
        String emoji = '😀' * 30000;
        Telescope.runInBatch(() {
          Telescope.record(LongIds('first 🚀'));
          Telescope.record(LongIds(emoji));
        }, batchId: uuid);
        Telescope.record(LongIds('same batch'), batchId: uuid);
        Telescope.endBatch(uuid);
        await Telescope.flush();
        List<StoredEntry> rows = await TelescopeStore(c)
            .list(EntryType.event, perPage: 10);
        expect(rows, hasLength(3));
        // one batch, one family
        expect(rows.map((StoredEntry e) => e.batchId).toSet(), hasLength(1));
        expect(rows.first.batchId.length, lessThanOrEqualTo(idLength));
        expect(rows.first.familyHash!.length, lessThanOrEqualTo(idLength));
        expect(rows.last.content['text'], 'first 🚀');
        List<String> tags = await TelescopeStore(c).tagsOf(rows.last.uuid);
        expect(tags, contains('🚀 launch'));
        expect(tags.map((String t) => t.length), everyElement(lessThan(256)));
        String big = jsonEncode(rows[1].content);
        expect(Shaper.utf8Length(big), lessThanOrEqualTo(64 * 1024 + 64));
      });

      test('A1: one bad row does not lose the others', () async {
        TelescopeStore store = TelescopeStore(c);
        IncomingEntry first = IncomingEntry(EntryType.log, <String, Object?>{
          'i': 0,
        });
        await store.insert(<IncomingEntry>[first]);
        // the same uuid again: that row fails, the others must stay
        List<IncomingEntry> part = <IncomingEntry>[
          IncomingEntry(EntryType.log, <String, Object?>{'i': 1}),
          first,
          IncomingEntry(EntryType.log, <String, Object?>{'i': 2}),
        ];
        await expectLater(
          store.insert(part),
          throwsA(
            isA<TelescopeWriteError>().having(
              (TelescopeWriteError e) => e.dropped,
              'dropped',
              1,
            ),
          ),
        );
        List<StoredEntry> rows = await store.list(EntryType.log);
        expect(rows.map((StoredEntry e) => e.content['i']).toSet(), <int>{
          0,
          1,
          2,
        });
      });
    });
  }

  test('A2: a value with nothing to hide is never rewritten', () {
    startTelescopeWith(
      testConfig('telescope', watchers: <Watcher>[]),
      TelescopeStore('telescope'),
    );
    for (String same in <String>[
      'Conference Room A',
      '東京都 渋谷区',
      'Tokyo: Shibuya',
      'see docs: 50% off',
      'not a url',
      'https://x.com/東京/a b',
      'C:\\path',
    ]) {
      expect(maskUrlText(same), same, reason: same);
    }
    expect(
      maskUrlText('https://x.com/東京?token=abc&q=ä b#frag'),
      'https://x.com/東京?token=********&q=ä b',
    );
    expect(maskUrlText('https://u:pw@x.com/a?b=1'), 'https://x.com/a?b=1');
    expect(
      maskUrlText('see docs: 50% off?token=1'),
      'see docs: 50% off********',
    );
    Shaper shaper = Shaper(
      hiddenFields: <String>{'token'},
      maxValueBytes: 1000,
      maxEntryBytes: 64 * 1024,
      urlMask: maskUrlText,
    );
    expect(
      shaper.shape(<String, Object?>{
        'location': 'Conference Room A',
        'uri': 'Tokyo: Shibuya',
        'url': 'see docs: 50% off',
      }),
      <String, Object?>{
        'location': 'Conference Room A',
        'uri': 'Tokyo: Shibuya',
        'url': 'see docs: 50% off',
      },
    );
    expect(
      hideHeaders(<String, Object?>{
        'referer': 'not a url',
        'location': 'https://x.com/東京?token=abc',
      }),
      <String, Object?>{
        'referer': 'not a url',
        'location': 'https://x.com/東京?token=********',
      },
    );
  });

  test('A3: Refresh with spaces around =', () {
    startTelescopeWith(
      testConfig('telescope', watchers: <Watcher>[]),
      TelescopeStore('telescope'),
    );
    expect(
      hideHeaders(<String, Object?>{'refresh': '5; URL = /x?token=abc'}),
      <String, Object?>{'refresh': '5; URL = /x?token=********'},
    );
  });

  test('A4: what the walk can not count makes the entry too big to keep '
      'raw', () {
    Shaper shaper() => Shaper(
      hiddenFields: <String>{},
      maxValueBytes: 1000,
      maxEntryBytes: 64 * 1024,
    );
    Map<String, Object?> deep = <String, Object?>{};
    Map<String, Object?> at = deep;
    for (int i = 0; i < 20; i++) {
      Map<String, Object?> next = <String, Object?>{};
      at['a'] = next;
      at = next;
    }
    for (Map<String, Object?> content in <Map<String, Object?>>[
      deep,
      <String, Object?>{'model': Pet()},
      <String, Object?>{'file': Upload()},
    ]) {
      Shaper s = shaper()..shape(content);
      expect(s.truncated, isTrue, reason: '$content');
    }
    Shaper plain = shaper()..shape(<String, Object?>{'a': 'b'});
    expect(plain.truncated, isFalse);
  });

  test('A4: filter and tag still get the raw entry of such an entry', () async {
    List<Object?> seen = <Object?>[];
    startTelescopeWith(
      testConfig(
        'telescope',
        watchers: <Watcher>[DumpWatcher()],
        filter: (IncomingEntry e) {
          seen.add(e.content['dump']);
          return true;
        },
        tag: (IncomingEntry e) {
          seen.add(e.content['dump']);
          return <String>[];
        },
        filterBatch: (List<IncomingEntry> b) => true,
      ),
      TelescopeStore('telescope'),
    );
    Pet pet = Pet();
    Telescope.runInBatch(() => Telescope.dump(pet), batchId: 'p');
    Telescope.endBatch('p');
    expect(seen, <Object?>[pet, pet]);
  });
}
