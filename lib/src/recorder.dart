import 'dart:async';
import 'dart:collection';
import 'dart:io' show stderr;
import 'dart:math';

import 'entry.dart';
import 'store.dart';
import 'telescope_config.dart';

/// Keeps the entries of this isolate in memory and writes them in
/// batches, on a timer in the root zone. A request never waits for it.
/// A failed write drops the entries and never reaches the app.
///
/// An entry goes through these steps:
/// 1. `Telescope` tags it (`TelescopeConfig.tag`, once) and encodes it.
///    With no batch filter and a fresh state it also runs the entry
///    filter, and an entry that it drops never comes here.
/// 2. [add]: it is held (it belongs to an open batch and there is a batch
///    filter), or it is a part of its own, or it waits in the buffer.
/// 3. A part is decided ([_decide]): the entry filter (or a monitored
///    tag) on each entry, then `filterBatch` on what passed. A part is
///    what an open batch has when it ends, when it is the oldest batch
///    and the buffer is full, or when it is older than [maxBatchAge].
///    The batch then stays open: its next entries make the next part.
///    An entry that is not in an open batch is a part of its own.
/// 4. [_write]: the buffer is written. Entries that wait for the entry
///    filter (the state was old) are decided with the fresh state.
///
/// The invariants:
/// - [_bytes] is the sum of the sizes of the held and the buffered
///   entries. It is never negative. An entry leaves it once: when it is
///   dropped or when its write starts.
/// - An entry is in at most one place (one held part or the buffer) and
///   is written at most once.
/// - An entry that the entry filter rejects is never written. A
///   monitored tag counts as a pass, at every step.
/// - With a batch filter, an entry is written only when its part passed
///   `filterBatch`, or it has a monitored tag.
/// - Nothing is written while the last known state is paused (an entry
///   recorded before a pause and written after it is dropped), nor after
///   [close].
/// - A held part is never older than [maxBatchAge] plus one tick.
/// - [_bytes] never goes over `maxBufferBytes`: an entry that does not
///   fit after the room was made is dropped.
class Recorder {
  Recorder(
    this.config,
    this.store, {
    this.maxBatchAge = const Duration(minutes: 1),
    Random? random,
    DateTime Function()? clock,
    this.onPart,
  }) : _random = random ?? Random(),
       _clock = clock ?? DateTime.now {
    // each isolate prunes at its own time, not all at once
    _nextPrune = _clock().add(_jitter(pruneEvery));
  }

  final TelescopeConfig config;
  final TelescopeStore store;

  /// a held part older than this is decided and written anyway
  final Duration maxBatchAge;

  /// for tests: told of each part before it is decided
  final void Function(List<IncomingEntry> part)? onPart;

  final Random _random;
  final DateTime Function() _clock;

  /// a write starts at once when this many entries wait
  static const int batchSize = 500;

  /// how often the pause switch and the monitored tags are read again
  static const Duration stateTtl = Duration(seconds: 2);

  /// how often old entries are removed, in each isolate (with a random
  /// part, so the isolates do not prune at the same time)
  static const Duration pruneEvery = Duration(minutes: 5);

  /// the rows of one prune query
  static const int pruneChunk = 500;

  List<IncomingEntry> _buffer = <IncomingEntry>[];

  /// the bytes of [_buffer] and of [_held]
  int _bytes = 0;

  /// the open batches, oldest first. Only with a batch filter.
  final LinkedHashMap<String, _Held> _held = LinkedHashMap<String, _Held>();

  Timer? _timer;
  Future<void>? _writing;

  /// set by [cancel]: no new entry, no timer, no prune
  bool _cancelled = false;

  /// set by [close] and [abort]: nothing is written any more
  bool _closed = false;

  bool _paused = false;

  /// the monitored tags, read from the table every [stateTtl]
  Set<String> monitored = <String>{};

  /// goes up with each change of the dashboard of this isolate; a read
  /// of the table that started before it is ignored
  int _stateVersion = 0;
  DateTime _stateReadAt = DateTime.utc(2000);
  Future<void>? _stateReading;
  late DateTime _nextPrune;
  Future<void>? _pruning;
  DateTime _warnedAt = DateTime.utc(2000);

  /// entries dropped because the buffer was full, for the warning
  int dropped = 0;

  /// true when the recording is paused, as of the last state read
  bool get paused => _paused;

  /// the bytes in memory, for tests
  int get bytes => _bytes;

  /// the ages of the held parts that have entries, for tests
  Iterable<Duration> get heldAges => <Duration>[
    for (_Held h in _held.values)
      if (h.entries.isNotEmpty) _clock().difference(h.openedAt),
  ];

  Duration _jitter(Duration base) =>
      base + Duration(milliseconds: _random.nextInt(base.inMilliseconds));

  // ---- the state of the table ----

  /// True when [entry] passes now: the entry filter, or a monitored tag.
  /// Null when the state is old (or a read runs): then the write
  /// decides, with the fresh state.
  bool? wanted(IncomingEntry entry) {
    if (_cancelled) return false;
    if (_stateReading != null || _clock().difference(_stateReadAt) > stateTtl) {
      _refreshState();
      return null;
    }
    if (_paused) return false;
    return passes(entry);
  }

  /// the entry filter, or a monitored tag
  bool passes(IncomingEntry e) {
    EntryFilter? filter = config.filter;
    return filter == null || _monitoredTag(e) || _safely(() => filter(e));
  }

  bool _monitoredTag(IncomingEntry e) =>
      monitored.isNotEmpty && e.tags.any(monitored.contains);

  void _refreshState() {
    if (_cancelled ||
        _stateReading != null ||
        _clock().difference(_stateReadAt) <= stateTtl) {
      return;
    }
    int version = _stateVersion;
    _stateReading = Zone.root.run(() async {
      try {
        var (bool paused, Set<String> tags) = await store.state();
        // the dashboard changed the state meanwhile: this read is old
        if (version != _stateVersion) return;
        _paused = paused;
        monitored = tags;
      } catch (error) {
        _warn('can not read the state: $error');
      } finally {
        // also after an error: no read on every entry while the database
        // is down
        _stateReadAt = _clock();
        _stateReading = null;
      }
    });
  }

  /// The dashboard of this isolate changed the state: use it at once.
  /// The other isolates read it within [stateTtl].
  void noteState({bool? paused, String? monitor, String? unmonitor}) {
    _stateVersion++;
    if (paused != null) _paused = paused;
    if (monitor != null) monitored = <String>{...monitored, monitor};
    if (unmonitor != null) {
      monitored = <String>{...monitored}..remove(unmonitor);
    }
  }

  // ---- entries in ----

  /// add the tags of `TelescopeConfig.tag` to [e], once
  void tag(IncomingEntry e) {
    EntryTagger? tagger = config.tag;
    EntryState state = stateOf(e);
    if (tagger == null || state.tagged) return;
    state.tagged = true;
    try {
      e.tags.addAll(tagger(e).map(fitTag));
    } catch (error) {
      _warn('the tag callback failed: $error');
    }
  }

  /// A request, job or task starts: with a batch filter (or with
  /// [hold]), hold its entries until [endBatch] or [discardBatch].
  void openBatch(String batchId, {bool hold = false}) {
    if ((config.filterBatch == null && !hold) || _cancelled) return;
    _held.putIfAbsent(batchId, () => _Held(_clock()));
  }

  /// The batch ended and its entries are not wanted (eg. a skipped
  /// scheduled run): drop the part that it holds. A part that was
  /// decided early stays decided.
  void discardBatch(String batchId) {
    _Held? held = _held.remove(batchId);
    if (held == null) return;
    for (IncomingEntry e in held.take()) {
      _bytes -= stateOf(e).size;
    }
  }

  /// the batch ended: decide its last part
  void endBatch(String batchId) {
    _Held? held = _held.remove(batchId);
    if (held != null) _decide(held.take());
  }

  void add(IncomingEntry entry) {
    if (_cancelled) return;
    _refreshState();
    int size = stateOf(entry).size;
    if (_bytes + size > config.maxBufferBytes) _makeRoom(entry.batchId, size);
    if (_bytes + size > config.maxBufferBytes) {
      dropped++;
      return;
    }
    _bytes += size;
    _Held? held = _held[entry.batchId];
    if (held != null) {
      // the age of a part starts with its first entry
      if (held.entries.isEmpty) held.openedAt = _clock();
      held.entries.add(entry);
      _schedule(config.flushInterval);
      return;
    }
    if (config.filterBatch != null) {
      // not in an open batch: a part of its own
      _decide(<IncomingEntry>[entry]);
      return;
    }
    _toBuffer(entry);
  }

  void _toBuffer(IncomingEntry entry) {
    _buffer.add(entry);
    _schedule(
      _buffer.length >= batchSize ? Duration.zero : config.flushInterval,
    );
  }

  /// Free bytes for an entry of [size] of [batchId]: write the buffer
  /// (its bytes are free when the write starts), then decide the oldest
  /// part of another batch (of this batch when it is the only one) and
  /// write it. Only while no write runs: the bytes of a running write are
  /// not free yet.
  void _makeRoom(String batchId, int size) {
    while (_writing == null && _bytes + size > config.maxBufferBytes) {
      if (_buffer.isEmpty) {
        String? oldest = _oldestHeldWithEntries(batchId);
        if (oldest == null) return;
        _decidePart(oldest);
        if (_buffer.isEmpty) continue;
      }
      _startWrite();
    }
  }

  /// the oldest open batch with entries, not [except] unless it is the
  /// only one
  String? _oldestHeldWithEntries(String except) {
    String? own;
    for (MapEntry<String, _Held> e in _held.entries) {
      if (e.value.entries.isEmpty) continue;
      if (e.key != except) return e.key;
      own = e.key;
    }
    return own;
  }

  /// decide the part that [batchId] has now; the batch stays open
  void _decidePart(String batchId) {
    _Held? held = _held[batchId];
    if (held == null) return;
    List<IncomingEntry> part = held.take();
    held.openedAt = _clock();
    _decide(part);
  }

  /// Decide one part: the entry filter (or a monitored tag) on each
  /// entry, then `filterBatch` on the entries that passed. A monitored
  /// entry is kept also when `filterBatch` says no. The kept entries go
  /// to the buffer; the others leave [_bytes].
  void _decide(List<IncomingEntry> part) {
    if (part.isEmpty) return;
    onPart?.call(part);
    List<IncomingEntry> passed = <IncomingEntry>[];
    for (IncomingEntry e in part) {
      EntryState state = stateOf(e);
      if (state.filtered || passes(e)) {
        passed.add(e);
      } else {
        _bytes -= state.size;
      }
    }
    BatchFilter? batchFilter = config.filterBatch;
    bool all =
        batchFilter == null ||
        passed.isEmpty ||
        _safely(() => batchFilter(passed));
    for (IncomingEntry e in passed) {
      EntryState state = stateOf(e);
      if (all || _monitoredTag(e)) {
        _bytes -= state.decided();
        _toBuffer(e);
      } else {
        _bytes -= state.size;
      }
    }
  }

  /// decide the held parts older than [maxBatchAge]
  void _decideOld() {
    DateTime now = _clock();
    for (String id in _held.keys.toList()) {
      _Held held = _held[id]!;
      if (held.entries.isNotEmpty &&
          now.difference(held.openedAt) >= maxBatchAge) {
        _decidePart(id);
      }
    }
  }

  // ---- writes ----

  void _schedule(Duration wait) {
    if (_cancelled) return;
    if (_timer != null && wait != Duration.zero) return;
    _timer?.cancel();
    // the root zone: the timer must not keep the zone of a request
    _timer = Zone.root.createTimer(wait, tick);
  }

  /// What the timer does: decide the old held parts, write the buffer,
  /// and look again while parts are held. Tests call it by hand.
  void tick() {
    _timer = null;
    _decideOld();
    unawaited(flush(held: false));
    if (_held.values.any((_Held h) => h.entries.isNotEmpty)) {
      _schedule(config.flushInterval);
    }
  }

  /// start a write of the buffer now (its bytes are free at once)
  void _startWrite() {
    if (_writing != null || _buffer.isEmpty) return;
    Future<void> write = _write();
    _writing = write;
    write.whenComplete(() {
      if (identical(_writing, write)) _writing = null;
    }).ignore();
  }

  /// Write every buffered entry. With [held] (a stop), the open batches
  /// are decided first, with what they have.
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
      _startWrite();
    }
  }

  Future<void> _write() async {
    // the bytes are free at once, before the first await
    List<IncomingEntry> entries = _buffer;
    _buffer = <IncomingEntry>[];
    for (IncomingEntry e in entries) {
      _bytes -= stateOf(e).size;
    }
    if (_closed) return;
    try {
      if (_clock().difference(_stateReadAt) > stateTtl) _refreshState();
      await _stateReading;
      if (dropped > 0) {
        _warn('$dropped entries were dropped: the buffer was full');
        dropped = 0;
      }
      if (_paused || _closed) return;
      // an entry recorded while the state was old: its filter now
      List<IncomingEntry> kept = <IncomingEntry>[
        for (IncomingEntry e in entries)
          if (stateOf(e).filtered || passes(e)) e,
      ];
      if (kept.isEmpty) return;
      await store.insert(kept);
      _maybePrune();
    } catch (error) {
      _warn('can not write entries: $error');
    }
  }

  // ---- the end ----

  /// take no new entry, start no timer and no prune; [flush] still
  /// writes what is left
  void cancel() {
    _cancelled = true;
    _timer?.cancel();
    _timer = null;
  }

  /// Write what is left (also the open batches), wait for a running
  /// prune, then write no more.
  Future<void> close() async {
    cancel();
    await flush();
    await _pruning;
    _closed = true;
  }

  /// [close] took too long: write nothing more, and stop the store
  /// between its queries
  void abort() {
    cancel();
    _closed = true;
    store.stopped = true;
  }

  /// start a prune in the background when it is time. The writes do not
  /// wait for it.
  void _maybePrune() {
    if (_cancelled || _pruning != null || _clock().isBefore(_nextPrune)) {
      return;
    }
    _nextPrune = _clock().add(_jitter(pruneEvery));
    _pruning = Zone.root.run(() async {
      try {
        await prune();
      } catch (error) {
        _warn('can not prune: $error');
      } finally {
        _pruning = null;
      }
    });
  }

  /// remove the entries over the age and count limits, [pruneChunk] rows
  /// a query
  Future<void> prune() async {
    if (config.pruneHours > 0) {
      await store.pruneBefore(
        DateTime.now().toUtc().subtract(Duration(hours: config.pruneHours)),
        chunk: pruneChunk,
      );
    }
    if (config.maxEntries > 0) {
      await store.keepNewest(config.maxEntries, chunk: pruneChunk);
    }
  }

  /// a filter that throws drops the entry
  bool _safely(bool Function() check) {
    try {
      return check();
    } catch (error) {
      _warn('a filter failed: $error');
      return false;
    }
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

/// the entries of the part that an open batch has now
class _Held {
  _Held(this.openedAt);

  /// when this part started
  DateTime openedAt;
  List<IncomingEntry> entries = <IncomingEntry>[];

  List<IncomingEntry> take() {
    List<IncomingEntry> part = entries;
    entries = <IncomingEntry>[];
    return part;
  }
}
