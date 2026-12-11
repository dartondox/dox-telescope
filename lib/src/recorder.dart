import 'dart:async';
import 'dart:io' show stderr;

import 'entry.dart';
import 'store.dart';
import 'telescope_config.dart';

/// Keeps the entries of this isolate in memory and writes them in
/// batches, on a timer in the root zone. A request never waits for it.
/// A failed write drops the entries and never reaches the app.
class Recorder {
  Recorder(this.config, this.store);

  final TelescopeConfig config;
  final TelescopeStore store;

  /// at most this many entries wait in memory. More are dropped, so a
  /// database that is down never fills the memory.
  static const int maxBuffered = 10000;

  /// a write starts at once when this many entries wait
  static const int batchSize = 500;

  List<IncomingEntry> _buffer = <IncomingEntry>[];
  Timer? _timer;
  Future<void>? _writing;
  bool _cancelled = false;

  bool _paused = false;

  /// the monitored tags, read from the table every [stateTtl]
  Set<String> monitored = <String>{};
  DateTime _stateReadAt = DateTime.utc(2000);
  DateTime _prunedAt = DateTime.utc(2000);
  DateTime _warnedAt = DateTime.utc(2000);

  /// how often the pause switch and the monitored tags are read again
  static const Duration stateTtl = Duration(seconds: 2);

  /// how often old entries are removed, in each isolate
  static const Duration pruneEvery = Duration(minutes: 5);

  void add(IncomingEntry entry) {
    if (_cancelled || _buffer.length >= maxBuffered) return;
    _buffer.add(entry);
    if (_buffer.length >= batchSize) {
      _schedule(Duration.zero);
    } else {
      _schedule(config.flushInterval);
    }
  }

  void _schedule(Duration wait) {
    if (_timer != null && wait != Duration.zero) return;
    _timer?.cancel();
    // the root zone: the timer must not keep the zone of a request
    _timer = Zone.root.createTimer(wait, () {
      _timer = null;
      unawaited(flush());
    });
  }

  /// stop the timer; [flush] still writes what is left
  void cancel() {
    _cancelled = true;
    _timer?.cancel();
    _timer = null;
  }

  /// write every waiting entry
  Future<void> flush() async {
    while (true) {
      Future<void>? running = _writing;
      if (running != null) {
        await running;
        continue;
      }
      if (_buffer.isEmpty) return;
      Future<void> write = _write();
      _writing = write;
      try {
        await write;
      } finally {
        _writing = null;
      }
    }
  }

  Future<void> _write() async {
    List<IncomingEntry> entries = _buffer;
    _buffer = <IncomingEntry>[];
    try {
      DateTime now = DateTime.now();
      if (now.difference(_stateReadAt) > stateTtl) {
        var (bool paused, Set<String> monitored) = await store.state();
        _paused = paused;
        monitored = monitored;
        _stateReadAt = now;
      }
      if (_paused) return;
      await store.insert(keep(entries));
      if (now.difference(_prunedAt) > pruneEvery) {
        _prunedAt = now;
        await prune();
      }
    } catch (error) {
      _warn(error);
    }
  }

  /// the entries that the filters keep
  List<IncomingEntry> keep(List<IncomingEntry> entries) {
    EntryTagger? tagger = config.tag;
    if (tagger != null) {
      for (IncomingEntry e in entries) {
        try {
          e.tags.addAll(tagger(e));
        } catch (error) {
          _warn(error);
        }
      }
    }
    EntryFilter? filter = config.filter;
    List<IncomingEntry> kept = <IncomingEntry>[
      for (IncomingEntry e in entries)
        if (filter == null || monitoredTag(e) || _safely(() => filter(e))) e,
    ];
    BatchFilter? batchFilter = config.filterBatch;
    if (batchFilter == null) return kept;
    Map<String, List<IncomingEntry>> batches = <String, List<IncomingEntry>>{};
    for (IncomingEntry e in kept) {
      (batches[e.batchId] ??= <IncomingEntry>[]).add(e);
    }
    return <IncomingEntry>[
      for (List<IncomingEntry> batch in batches.values)
        if (_safely(() => batchFilter(batch))) ...batch,
    ];
  }

  bool monitoredTag(IncomingEntry e) =>
      monitored.isNotEmpty && e.tags.any(monitored.contains);

  /// a filter that throws drops the entry
  bool _safely(bool Function() check) {
    try {
      return check();
    } catch (error) {
      _warn(error);
      return false;
    }
  }

  /// remove the entries over the age and count limits
  Future<void> prune() async {
    if (config.pruneHours > 0) {
      await store.pruneBefore(
        DateTime.now().toUtc().subtract(Duration(hours: config.pruneHours)),
      );
    }
    if (config.maxEntries > 0) await store.keepNewest(config.maxEntries);
  }

  /// one line a minute at most: the app must not drown in them
  void _warn(Object error) {
    DateTime now = DateTime.now();
    if (now.difference(_warnedAt) < const Duration(minutes: 1)) return;
    _warnedAt = now;
    // stderr, not Logger: the log watcher would record the warning
    stderr.writeln('[telescope] can not write entries: $error');
  }
}
