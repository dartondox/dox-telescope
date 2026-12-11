import 'package:dox_cache/dox_cache.dart' show CacheStore, MemoryDriver;
import 'package:dox_core/dox_core.dart' hide Schema;
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_scheduler/dox_scheduler.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/telescope.dart' show startTelescopeWith;
import 'package:test/test.dart';

import 'support.dart';

/// keeps the written entries in memory
class MemStore extends TelescopeStore {
  MemStore() : super('telescope');

  List<IncomingEntry> written = <IncomingEntry>[];

  @override
  Future<void> insert(List<IncomingEntry> entries) async =>
      written.addAll(entries);

  @override
  Future<(bool, Set<String>)> state() async => (false, <String>{});
}

/// its own file: the wrapper of Telescope goes around an `around` that
/// is there before Telescope starts, once per isolate
void main() {
  setUpAll(() {
    SqlQueryBuilder.initializeWithDatabaseConfig(dbConfig);
    Dox().isWebServer = true;
  });

  tearDown(Telescope.stop);

  test('A13: a chained around that throws still ends the batch', () async {
    MemStore store = MemStore();
    String c = testConnection;
    List<String> seen = <String>[];
    Scheduler.around = (ScheduledTask t, TaskRun run) async {
      seen.add('app');
      await run();
      throw StateError('outer tool');
    };
    addTearDown(() => Scheduler.around = null);
    startTelescopeWith(
      testConfig(
        c,
        watchers: <Watcher>[ScheduleWatcher()],
        filterBatch: (List<IncomingEntry> es) => true,
      ),
      store,
    );
    Schedule s = Schedule();
    s.call('t', () => seen.add('work'));
    Scheduler scheduler = Scheduler(
      tasks: s.tasks,
      store: CacheStore(MemoryDriver()),
      out: StringBuffer(),
      err: StringBuffer(),
    );
    await scheduler.runTask(s.tasks.single, DateTime.now(), force: true);
    await Telescope.flush();
    // the around of the app runs inside the one of Telescope
    expect(seen.take(2), <String>['app', 'work']);
    expect(store.written, isNotEmpty);
  });
}
