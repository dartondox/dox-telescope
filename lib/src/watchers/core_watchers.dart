import 'package:dox_core/dox_core.dart';
import 'package:dox_orm/dox_orm.dart';

import '../entry.dart';
import '../telescope.dart';
import '../watcher.dart';
import 'package_watchers.dart';
import 'queue_watcher.dart';
import 'request_watcher.dart';

/// Every watcher. A watcher of a package that the app does not use
/// (eg. no mailer, no Redis) gets no call and records nothing.
List<Watcher> defaultWatchers() => <Watcher>[
  RequestWatcher(),
  QueryWatcher(),
  ExceptionWatcher(),
  LogWatcher(),
  DumpWatcher(),
  JobWatcher(),
  BatchWatcher(),
  ScheduleWatcher(),
  CacheWatcher(),
  GateWatcher(),
  HttpClientWatcher(),
  MailWatcher(),
  NotificationWatcher(),
  ModelWatcher(),
  RedisWatcher(),
  ViewWatcher(),
];

/// Records each query of every connection: SQL, values, time and
/// connection name. It uses `SqlQueryBuilder().listen`, so it works on
/// Postgres, MySQL and SQLite. Telescope's own queries are not recorded.
class QueryWatcher extends Watcher {
  QueryWatcher({this.slowMs = 100});

  /// a query slower than this gets the tag `slow`
  final int slowMs;

  @override
  EntryType get type => EntryType.query;

  @override
  void start() => SqlQueryBuilder().listen(onQuery);

  @override
  void stop() => SqlQueryBuilder().removeListener(onQuery);

  void onQuery(QueryEvent e) {
    if (Telescope.isOwnWork) return;
    double ms = e.time.inMicroseconds / 1000;
    bool slow = ms >= slowMs;
    Telescope.record(
      EntryType.query,
      <String, Object?>{
        'connection': e.connection,
        'sql': Telescope.cut(e.sql),
        'bindings': Telescope.safe(e.bindings),
        'time': ms,
        'slow': slow,
      },
      tags: <String>[if (slow) 'slow'],
      // the same SQL twice in one request is a duplicate
      familyHash: IncomingEntry.hash(e.sql),
    );
  }
}

/// Records each error of a request that Dox reports (not a 4xx), with
/// its type, message, place and stack. The same type thrown at the same
/// place gets the same family hash, so the dashboard counts them.
class ExceptionWatcher extends Watcher {
  @override
  EntryType get type => EntryType.exception;

  @override
  void start() => ExceptionHandler.listen(onError);

  @override
  void stop() => ExceptionHandler.removeListener(onError);

  void onError(Object error, StackTrace stack) => record(error, stack);

  /// record [error]. Also for errors that the app catches itself.
  static void record(Object error, StackTrace stack, {String? batchId}) {
    String trace = stack.toString();
    String place = _place(trace);
    String kind = '${error.runtimeType}';
    Telescope.record(
      EntryType.exception,
      <String, Object?>{
        'class': kind,
        'message': Telescope.cut('$error'),
        'place': place,
        'trace': Telescope.cut(trace),
      },
      tags: <String>[kind],
      familyHash: IncomingEntry.hash('$kind|$place'),
      batchId: batchId,
    );
  }

  /// the first frame of [trace], like `package:app/x.dart 12:5`
  static String _place(String trace) {
    for (String line in trace.split('\n')) {
      String l = line.trim();
      if (l.isEmpty) continue;
      // `#0      main (file:///a.dart:3:5)` or `package:a/b.dart 3:5  main`
      Match? m = RegExp(r'\((.+)\)$').firstMatch(l);
      return m?.group(1) ?? l.split(RegExp(r'\s+')).first;
    }
    return '';
  }
}

/// Records each line of `Logger.log`, also when the console logger is
/// off. Lines below [level] are skipped.
class LogWatcher extends Watcher {
  LogWatcher({this.level = 'debug'});

  /// the lowest level that is recorded, like `info` or `warn`
  final String level;

  @override
  EntryType get type => EntryType.log;

  @override
  void start() => Logger.listen(onLog);

  @override
  void stop() => Logger.removeListener(onLog);

  void onLog(LogEvent e) {
    if (Telescope.isOwnWork || !Logger.shouldLog(e.level, level)) return;
    Telescope.record(
      EntryType.log,
      <String, Object?>{
        'level': e.level,
        'message': Telescope.cut('${e.message}'),
        'context': Telescope.safe(e.data),
        'source': e.tag,
      },
      tags: <String>[e.level],
    );
  }
}

/// Turns on `Telescope.dump`.
class DumpWatcher extends Watcher {
  @override
  EntryType get type => EntryType.dump;

  @override
  void start() {}

  @override
  void stop() {}
}
