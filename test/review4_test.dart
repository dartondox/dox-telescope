import 'package:dox_cache/dox_cache.dart' show CacheStore, MemoryDriver;
import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_scheduler/dox_scheduler.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/entry.dart';
import 'package:dox_telescope/src/recorder.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/telescope.dart'
    show recordContent, recordLater, startTelescopeWith;
import 'package:dox_telescope/src/watchers/package_watchers.dart'
    show recordModelEvent;
import 'package:test/test.dart';

import 'support.dart';

class MemStore extends TelescopeStore {
  MemStore() : super('telescope');

  int stateCalls = 0;
  List<IncomingEntry> written = <IncomingEntry>[];

  @override
  Future<void> insert(List<IncomingEntry> entries) async =>
      written.addAll(entries);

  @override
  Future<(bool, Set<String>)> state() async {
    stateCalls++;
    return (false, <String>{});
  }
}

IncomingEntry sized(
  String batch,
  int size, {
  EntryType type = EntryType.log,
  List<String>? tags,
}) {
  IncomingEntry e = IncomingEntry(
    type,
    <String, Object?>{'m': 'x'},
    batchId: batch,
    tags: tags,
  );
  stateOf(e)
    ..json = '{}'
    ..size = size;
  return e;
}

bool hasError(List<IncomingEntry> b) =>
    b.any((IncomingEntry e) => e.type == EntryType.exception);

/// a model with its own visibility rules
class Shown extends Model<Shown> {
  @override
  String get tableName => 'shown';

  @override
  List<String> get visibleFields => <String>['name'];

  @override
  Map<String, dynamic> getChanges() => <String, dynamic>{
    'name': 'ann',
    'api_note': 'not shown',
  };
}

void main() {
  setUpAll(() {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    Dox().isWebServer = true;
  });

  tearDown(Telescope.stop);

  test(
    'R1: entries after an early release still go through filterBatch',
    () async {
      MemStore store = MemStore();
      Recorder r = Recorder(
        TelescopeConfig(
          filter: keepAll,
          filterBatch: hasError,
          maxBufferBytes: 1000,
          flushInterval: const Duration(milliseconds: 5),
        ),
        store,
      );
      r.openBatch('long');
      for (int i = 0; i < 10; i++) {
        r.add(sized('long', 100));
      }
      // the same batch: an early release, then the rest is held again
      for (int i = 0; i < 5; i++) {
        r.add(sized('long', 100, type: EntryType.request));
      }
      r.endBatch('long');
      await r.flush();
      expect(store.written, isEmpty);
      expect(r.bytes, 0);
    },
  );

  test('R2: a monitored entry is kept when filterBatch says no', () async {
    MemStore store = MemStore();
    Recorder r = Recorder(
      TelescopeConfig(filter: keepAll, filterBatch: hasError),
      store,
    );
    r.monitored = <String>{'vip'};
    r.openBatch('b');
    r.add(sized('b', 100, tags: <String>['vip']));
    r.add(sized('b', 100));
    r.endBatch('b');
    await r.flush();
    expect(store.written, hasLength(1));
    expect(store.written.single.tags, <String>['vip']);
    expect(r.bytes, 0);
  });

  test('R3: a closed recorder reads no state', () async {
    MemStore store = MemStore();
    Recorder r = Recorder(TelescopeConfig(filter: keepAll), store);
    await r.close();
    int before = store.stateCalls;
    r.wanted(sized('x', 10));
    r.add(sized('x', 10));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(store.stateCalls, before);
  });

  test(
    'A4: a skipped task is not recorded; failed only for a failure',
    () async {
      MemStore store = MemStore();
      startTelescopeWith(
        testConfig(testConnection, watchers: <Watcher>[ScheduleWatcher()]),
        store,
      );
      Schedule s = Schedule();
      s.call('never', () {}).when(() => false);
      s.call('ok', () {});
      Scheduler scheduler = Scheduler(
        tasks: s.tasks,
        store: CacheStore(MemoryDriver()),
        out: StringBuffer(),
        err: StringBuffer(),
      );
      DateTime now = DateTime.now();
      expect(await scheduler.runTask(s.tasks[0], now), TaskOutcome.skipped);
      await scheduler.runTask(s.tasks[1], now, force: true);
      await Telescope.flush();
      expect(store.written, hasLength(1));
      expect(store.written.single.tags, isNot(contains('failed')));
    },
  );

  test('A5: model changes follow the rules of toJson()', () async {
    MemStore store = MemStore();
    startTelescopeWith(
      testConfig(testConnection, watchers: <Watcher>[ModelWatcher()]),
      store,
    );
    Telescope.runInBatch(
      () => recordModelEvent(ModelEvent.updated, Shown()..tempIdValue = 1),
      batchId: 'm',
    );
    await Telescope.flush();
    expect(
      stateOf(store.written.single).json,
      contains('"changes":{"name":"ann"}'),
    );
  });

  test('A8: stop() waits for a record that waits for its timer', () async {
    MemStore store = MemStore();
    startTelescopeWith(
      testConfig(testConnection, watchers: <Watcher>[DumpWatcher()]),
      store,
    );
    // the same microtask: the timer of recordLater has not run yet
    recordLater(
      () => recordContent(EntryType.dump, <String, Object?>{
        'dump': 'last',
      }, batchId: 'r'),
    );
    await Telescope.stop();
    expect(store.written, hasLength(1));
  });

  test('A7: the filter gets the raw content in every path', () async {
    List<Object?> seen = <Object?>[];
    MemStore store = MemStore();
    startTelescopeWith(
      testConfig(
        testConnection,
        watchers: <Watcher>[DumpWatcher()],
        filter: (IncomingEntry e) {
          seen.add(e.content['dump']);
          return true;
        },
        filterBatch: (List<IncomingEntry> b) => true,
      ),
      store,
    );
    String long = 'x' * 40000;
    Telescope.runInBatch(() => Telescope.dump(long), batchId: 'b');
    Telescope.endBatch('b');
    await Telescope.flush();
    expect(seen.single, long);
  });

  test(
    'A6: a stopped store runs no more query of a chunked write or prune',
    () async {
      String c = testConnection;
      await remakeTables(c);
      TelescopeStore table = TelescopeStore(c);
      await table.insert(<IncomingEntry>[
        for (int i = 0; i < 3; i++)
          IncomingEntry(EntryType.log, <String, Object?>{'i': i}),
      ]);
      TelescopeStore stopped = TelescopeStore(c)..stopped = true;
      await stopped.insert(<IncomingEntry>[
        IncomingEntry(EntryType.log, <String, Object?>{'i': 9}),
      ]);
      await stopped.pruneBefore(
        DateTime.now().toUtc().add(const Duration(days: 1)),
      );
      await stopped.keepNewest(0);
      expect(await table.list(EntryType.log), hasLength(3));
    },
  );
}
