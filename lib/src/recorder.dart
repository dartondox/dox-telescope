import 'dart:async';
import 'dart:collection';
import 'dart:io' show stderr;

import 'entry.dart';
import 'store.dart';
import 'telescope_config.dart';

/// Keeps the entries of this isolate in memory and writes them in
/// batches, on a timer in the root zone. A request never waits for it.
/// A failed write drops the entries and never reaches the app.
///
/// With `TelescopeConfig.filterBatch`, the entries of an open batch (a
/// running request, job or task) wait until it ends, so the filter sees
/// all of them.
class Recorder {
  Recorder(this.config, this.store);

  final TelescopeConfig config;
  final TelescopeStore store;

  /// a write starts at once when this many entries wait
  static const int batchSize = 500;

  List<IncomingEntry> _buffer = <IncomingEntry>[];

  /// the bytes of [_buffer] and of the held batches
  int _bytes = 0;

  /// the entries of the open batches, oldest batch first. Only with a
  /// batch filter.
  final LinkedHashMap<String, List<IncomingEntry>> _held =
      LinkedHashMap<String, List<IncomingEntry>>();

  Timer? _timer;
  Future<void>? _writing;
  bool _cancelled = false;

  bool _paused = false;

  /// the monitored tags, read from the table every [stateTtl]
  Set<String> monitored = <String>{};
  DateTime _stateReadAt = DateTime.utc(2000);
  DateTime _prunedAt = DateTime.utc(2000);
  DateTime _warnedAt = DateTime.utc(2000);

  /// entries dropped because the buffer was full, for the warning
  int dropped = 0;

  /// how often the pause switch and the monitored tags are read again
  static const Duration stateTtl = Duration(seconds: 2);

  /// how often old entries are removed, in each isolate
  static const Duration pruneEvery = Duration(minutes: 5);

  /// a request, job or task starts: hold its entries until [endBatch]
  void openBatch(String batchId) {
    if (config.filterBatch == null || _cancelled) return;
    _held.putIfAbsent(batchId, () => <IncomingEntry>[]);
  }

  /// the batch ended: filter it and let it be written
  void endBatch(String batchId) {
    List<IncomingEntry>? entries = _held.remove(batchId);
    if (entries == null || entries.isEmpty) return;
    _release(entries);
  }

  void add(IncomingEntry entry) {
    if (_cancelled) return;
    if (_bytes + entry.size > config.maxBufferBytes) {
      // the oldest open batch goes first, then new entries are dropped
      if (_held.isNotEmpty) {
        String oldest = _held.keys.first;
        _release(_held.remove(oldest)!);
      }
      if (_bytes + entry.size > config.maxBufferBytes) {
        dropped++;
        _schedule(Duration.zero);
        return;
      }
    }
    _bytes += entry.size;
    List<IncomingEntry>? held = _held[entry.batchId];
    if (held != null) {
      held.add(entry);
      return;
    }
    _buffer.add(entry);
    _schedule(
      _buffer.length >= batchSize ? Duration.zero : config.flushInterval,
    );
  }

  /// move [entries] of one batch to the buffer, after the batch filter
  void _release(List<IncomingEntry> entries) {
    BatchFilter? filter = config.filterBatch;
    EntryFilter? each = config.filter;
    // the batch filter sees the entries that the entry filter keeps
    List<IncomingEntry> kept = <IncomingEntry>[
      for (IncomingEntry e in entries)
        if (each == null || _monitoredTag(e) || _safely(() => each(e))) e,
    ];
    if (filter != null && !_safely(() => filter(kept))) {
      for (IncomingEntry e in entries) {
        _bytes -= e.size;
      }
      return;
    }
    _buffer.addAll(entries);
    _schedule(config.flushInterval);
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

  /// stop the timer; [flush] still writes what is left, also the held
  /// batches
  void cancel() {
    _cancelled = true;
    _timer?.cancel();
    _timer = null;
  }

  /// write every waiting entry. The held batches go too: this runs at
  /// shutdown.
  Future<void> flush({bool held = true}) async {
    if (held) {
      for (String id in _held.keys.toList()) {
        endBatch(id);
      }
    }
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
    for (IncomingEntry e in entries) {
      _bytes -= e.size;
    }
    try {
      DateTime now = DateTime.now();
      if (now.difference(_stateReadAt) > stateTtl) {
        var (bool paused, Set<String> tags) = await store.state();
        _paused = paused;
        monitored = tags;
        _stateReadAt = now;
      }
      if (dropped > 0) {
        _warn('$dropped entries were dropped: the buffer was full');
        dropped = 0;
      }
      if (_paused) return;
      await store.insert(keep(entries));
      if (now.difference(_prunedAt) > pruneEvery) {
        _prunedAt = now;
        await prune();
      }
    } catch (error) {
      _warn('can not write entries: $error');
    }
  }

  /// the entries that the tagger and the entry filter keep. Monitored
  /// tags win over the filter.
  List<IncomingEntry> keep(List<IncomingEntry> entries) {
    EntryTagger? tagger = config.tag;
    if (tagger != null) {
      for (IncomingEntry e in entries) {
        try {
          e.tags.addAll(tagger(e));
        } catch (error) {
          _warn('the tag callback failed: $error');
        }
      }
    }
    EntryFilter? filter = config.filter;
    return <IncomingEntry>[
      for (IncomingEntry e in entries)
        if (filter == null || _monitoredTag(e) || _safely(() => filter(e))) e,
    ];
  }

  bool _monitoredTag(IncomingEntry e) =>
      monitored.isNotEmpty && e.tags.any(monitored.contains);

  /// a filter that throws drops the entry
  bool _safely(bool Function() check) {
    try {
      return check();
    } catch (error) {
      _warn('a filter failed: $error');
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
  void _warn(String text) {
    DateTime now = DateTime.now();
    if (now.difference(_warnedAt) < const Duration(minutes: 1)) return;
    _warnedAt = now;
    // stderr, not Logger: the log watcher would record the warning
    stderr.writeln('[telescope] $text');
  }
}
