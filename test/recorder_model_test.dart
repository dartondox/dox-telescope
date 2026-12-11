import 'dart:math';

import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/entry.dart';
import 'package:dox_telescope/src/recorder.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/telescope.dart' show prepareEntry;
import 'package:test/test.dart';

/// A model-based test of the recorder: a seeded random run of records,
/// batch ends and discards, ticks, full buffers, old batches, monitored
/// tags, pauses, failed writes and a close. The model knows what each
/// entry is, sees each part that the recorder decides, and checks:
/// - what is written is allowed (the entry filter, the part passed the
///   batch filter or a monitored tag; once; not paused; not closed)
/// - what must be written is written, exactly once, unless a pause, a
///   failed write or a lack of room came after it
/// - the bytes, the cap and the age of the held parts, at every step

/// what the model knows of one entry
class Fact {
  Fact(this.entry, this.step, this.keep, this.vip, this.error);

  final IncomingEntry entry;

  /// the step it was recorded at
  final int step;

  /// the entry filter passes it
  final bool keep;

  /// it has the tag `vip`
  final bool vip;

  /// it is an exception (the batch filter wants one)
  final bool error;

  /// `vip` was monitored at some time while it was in memory
  bool vipMonitored = false;

  /// the recorder may write it
  bool allowed = false;

  /// the recorder must write it (unless excused), from this step
  int? mustFrom;

  /// it went out: dropped for room, or its batch was discarded
  bool gone = false;

  /// it was in a write that failed
  bool failed = false;

  /// the recording was paused when it was recorded
  bool pausedAtRecord = false;

  /// the entry filter ran at record time (an oversized entry): its result
  bool? prePassed;

  int written = 0;
}

class ModelStore extends TelescopeStore {
  ModelStore(this.onInsert, this.onFail) : super('telescope');

  final void Function(List<IncomingEntry> entries) onInsert;
  final void Function(List<IncomingEntry> entries) onFail;

  bool paused = false;
  Set<String> tags = <String>{};
  bool failNext = false;
  int inserts = 0;

  /// how many entries one insert keeps; null: all (a mutation knob)
  int? keepOnly;

  @override
  Future<void> insert(List<IncomingEntry> entries) async {
    inserts++;
    if (failNext) {
      failNext = false;
      onFail(entries);
      throw StateError('the database is down');
    }
    onInsert(keepOnly == null ? entries : entries.take(keepOnly!).toList());
  }

  @override
  Future<(bool, Set<String>)> state() async => (paused, tags);
}

Future<void> run(
  int seed, {
  required bool batchFilter,
  int cap = 3000,
  bool realSizes = false,
}) async {
  Random rng = Random(seed);
  DateTime now = DateTime.utc(2026);
  const Duration maxAge = Duration(seconds: 90);
  Map<String, Fact> facts = <String, Fact>{};
  bool closed = false;
  int step = 0;
  List<String> broken = <String>[];
  // the steps of the pauses and the failed writes: they excuse an entry
  // that must be written and is not
  List<int> pauses = <int>[];
  late Recorder r;
  late ModelStore store;

  bool monitoredNow() => r.monitored.contains('vip');

  void onInsert(List<IncomingEntry> entries) {
    if (closed) broken.add('a write after close');
    if (r.paused) broken.add('a write while paused');
    for (IncomingEntry e in entries) {
      Fact f = facts[e.uuid]!;
      f.written++;
      if (f.written > 1) broken.add('written twice');
      bool monitored = f.vip && f.vipMonitored;
      // with no batch filter, an entry is decided at its write
      bool ok = f.allowed || (!batchFilter && (f.keep || monitored));
      if (!ok) broken.add('written, but not allowed (step ${f.step})');
    }
  }

  void onPart(List<IncomingEntry> part) {
    // the decision of one part, as the model sees it
    List<Fact> passed = <Fact>[
      for (IncomingEntry e in part)
        if (facts[e.uuid]!.prePassed ??
            (facts[e.uuid]!.keep || (facts[e.uuid]!.vip && monitoredNow())))
          facts[e.uuid]!,
    ];
    bool partOk = !batchFilter || passed.any((Fact f) => f.error);
    for (Fact f in passed) {
      if (partOk || (f.vip && monitoredNow())) {
        f.allowed = true;
        f.mustFrom ??= step;
      }
    }
  }

  store = ModelStore(onInsert, (List<IncomingEntry> entries) {
    for (IncomingEntry e in entries) {
      facts[e.uuid]!.failed = true;
    }
  });
  TelescopeConfig config = TelescopeConfig(
    filter: (IncomingEntry e) => e.content['keep'] == true,
    filterBatch: batchFilter
        ? (List<IncomingEntry> b) =>
              b.any((IncomingEntry e) => e.type == EntryType.exception)
        : null,
    maxBufferBytes: cap,
    // small entries in the real sizing run, so some are oversized
    maxEntryBytes: realSizes ? 2048 : 64 * 1024,
    // the test ticks by hand
    flushInterval: const Duration(hours: 1),
  );
  if (realSizes) {
    // the hidden fields and the URL rules of prepareEntry
    Telescope.start(TelescopeConfig(enabled: true, watchers: <Watcher>[]));
  }
  r = Recorder(
    config,
    store,
    maxBatchAge: maxAge,
    clock: () => now,
    onPart: onPart,
  );

  List<String> open = <String>[];
  int next = 0;
  int alone = 0;

  void noteVip() {
    if (!monitoredNow()) return;
    for (Fact f in facts.values) {
      if (f.vip && f.written == 0) f.vipMonitored = true;
    }
  }

  void record(String batch) {
    bool error = rng.nextDouble() < 0.15;
    bool keep = rng.nextDouble() < 0.8;
    bool vip = rng.nextDouble() < 0.2;
    IncomingEntry e = IncomingEntry(
      error ? EntryType.exception : EntryType.log,
      <String, Object?>{
        'keep': keep,
        if (realSizes) 'text': 'x' * rng.nextInt(rng.nextBool() ? 300 : 12000),
      },
      batchId: batch,
      tags: <String>[if (vip) 'vip'],
    );
    Fact f = Fact(e, step, keep, vip, error);
    f.pausedAtRecord = r.paused;
    facts[e.uuid] = f;
    noteVip();
    if (realSizes) {
      bool monitoredAtRecord = f.vip && monitoredNow();
      if (!prepareEntry(e, config, r)) {
        f.gone = true;
        return;
      }
      // an oversized entry: the entry filter ran now
      if (stateOf(e).filtered) f.prePassed = keep || monitoredAtRecord;
    } else {
      stateOf(e)
        ..json = '{}'
        ..rawSize = 100
        ..size = 100 + rng.nextInt(300);
    }
    int dropped = r.dropped;
    r.add(e);
    if (r.dropped > dropped) f.gone = true;
    if (!batchFilter && !f.gone && keep && !r.paused) f.mustFrom ??= step;
  }

  for (step = 0; step < 3000; step++) {
    int op = rng.nextInt(100);
    if (op < 8) {
      String id = 'b${next++}';
      open.add(id);
      r.openBatch(id, hold: !batchFilter && rng.nextBool());
    } else if (op < 45 && open.isNotEmpty) {
      record(open[rng.nextInt(open.length)]);
    } else if (op < 55) {
      // not in an open batch: each one alone
      record('alone${alone++}');
    } else if (op < 63 && open.isNotEmpty) {
      r.endBatch(open.removeAt(rng.nextInt(open.length)));
    } else if (op < 65 && open.isNotEmpty) {
      String id = open.removeAt(rng.nextInt(open.length));
      for (Fact f in facts.values) {
        if (f.entry.batchId == id && f.written == 0 && f.mustFrom == null) {
          f.gone = true;
        }
      }
      r.discardBatch(id);
    } else if (op < 78) {
      now = now.add(Duration(seconds: rng.nextInt(50)));
      r.tick();
      await Future<void>.delayed(Duration.zero);
    } else if (op < 84) {
      if (rng.nextBool()) {
        store.tags = <String>{'vip'};
        r.noteState(monitor: 'vip');
        noteVip();
      } else {
        store.tags = <String>{};
        r.noteState(unmonitor: 'vip');
      }
    } else if (op < 88) {
      store.paused = !store.paused;
      r.noteState(paused: store.paused);
      pauses.add(step);
    } else if (op < 91) {
      store.failNext = true;
    } else {
      await r.flush(held: false);
    }
    expect(broken, isEmpty, reason: 'step $step');
    expect(r.bytes, greaterThanOrEqualTo(0), reason: 'step $step');
    expect(r.bytes, lessThanOrEqualTo(cap), reason: 'step $step');
    for (Duration age in r.heldAges) {
      expect(age, lessThan(maxAge), reason: 'an old part at step $step');
    }
  }
  // the end: no pause, every batch ends, everything is written
  store.paused = false;
  r.noteState(paused: false);
  await r.close();
  closed = true;
  expect(broken, isEmpty);
  expect(r.bytes, 0);
  // what had to be written was written, unless a pause or a failed write
  // came after it
  for (Fact f in facts.values) {
    int? from = f.mustFrom;
    if (from == null || f.gone || f.failed || f.written == 1) continue;
    bool excused = f.pausedAtRecord || pauses.any((int p) => p >= f.step);
    expect(excused, isTrue, reason: 'not written (recorded at ${f.step})');
  }
  int before = store.inserts;
  record('after');
  await r.flush();
  expect(store.inserts, before, reason: 'a write after close');
  if (realSizes) await Telescope.stop();
}

void main() {
  for (int seed in <int>[1, 2, 3, 4, 5, 42, 1234]) {
    test('with a batch filter, seed $seed', () async {
      await run(seed, batchFilter: true);
    });
    test('with no batch filter, seed $seed', () async {
      await run(seed, batchFilter: false);
    });
    test('with a batch filter and a big buffer, seed $seed', () async {
      await run(seed, batchFilter: true, cap: 200000);
    });
    test('with real sizes, seed $seed', () async {
      await run(seed, batchFilter: true, cap: 400000, realSizes: true);
    });
  }
}
