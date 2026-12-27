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
  EventWatcher(),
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
  InertiaWatcher(),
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
  void start() => SqlQueryBuilder().listen(_onQuery);

  @override
  void stop() => SqlQueryBuilder().removeListener(_onQuery);

  void _onQuery(QueryEvent e) {
    if (Telescope.isOwnWork) return;
    double ms = e.time.inMicroseconds / 1000;
    bool slow = ms >= slowMs;
    recordContent(
      EntryType.query,
      <String, Object?>{
        'connection': e.connection,
        'sql': Telescope.cut(e.sql),
        // before the bindings: large bindings can fill the entry, and the
        // fields after them are cut
        'time': ms,
        'slow': slow,
        'bindings': e.bindings,
      },
      tags: <String>[if (slow) 'slow'],
      // the same SQL twice in one request is a duplicate
      familyHash: hashText(e.sql),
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
  void start() => ExceptionHandler.listen(_onError);

  @override
  void stop() => ExceptionHandler.removeListener(_onError);

  void _onError(Object error, StackTrace stack) =>
      recordException(error, stack);
}

/// record [error], with [message] in place of its text. Not exported.
void recordException(
  Object error,
  StackTrace stack, {
  String? batchId,
  String? message,
}) {
  String trace = stack.toString();
  String place = _place(trace);
  String kind = '${error.runtimeType}';
  recordContent(
    EntryType.exception,
    <String, Object?>{
      'class': kind,
      'message': message ?? Telescope.cut('$error'),
      'place': place,
      'trace': Telescope.cut(trace),
    },
    tags: <String>[kind],
    familyHash: hashText('$kind|$place'),
    batchId: batchId,
  );
}

/// the first frame of [trace], like `package:app/x.dart 12:5`
String _place(String trace) {
  for (String line in trace.split('\n')) {
    String l = line.trim();
    if (l.isEmpty) continue;
    // `#0      main (file:///a.dart:3:5)` or `package:a/b.dart 3:5  main`
    Match? m = RegExp(r'\((.+)\)$').firstMatch(l);
    return m?.group(1) ?? l.split(RegExp(r'\s+')).first;
  }
  return '';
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
  void start() => Logger.listen(_onLog);

  @override
  void stop() => Logger.removeListener(_onLog);

  void _onLog(LogEvent e) {
    if (Telescope.isOwnWork || !Logger.shouldLog(e.level, level)) return;
    recordContent(
      EntryType.log,
      <String, Object?>{
        'level': e.level,
        'message': Telescope.cut('${e.message}'),
        'context': e.data,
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

/// Turns on the Events page, for `Telescope.record` with a
/// `TelescopeEntry` of the type `event` (the events of the app or of a
/// package). It listens to nothing itself.
class EventWatcher extends Watcher {
  @override
  EntryType get type => EntryType.event;

  @override
  void start() {}

  @override
  void stop() {}
}
