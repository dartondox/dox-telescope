import 'dart:math';

import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/entry.dart';
import 'package:dox_telescope/src/recorder.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:test/test.dart';

/// A model-based test of the recorder: a seeded random run of records,
/// batch ends, ticks, full buffers, old batches, monitored tags, pauses,
/// failed writes and a close. After each step it checks the invariants
/// of the doc comment of `Recorder` against a small model of what was
/// recorded.

/// what the model knows of one entry
class Fact {
  Fact(this.entry, this.keep, this.vip, this.error);

  final IncomingEntry entry;

  /// the entry filter passes it
  final bool keep;

  /// it has the tag `vip`
  final bool vip;

  /// it is an exception (the batch filter wants one)
  final bool error;

  /// `vip` was monitored at some time while it was in memory
  bool vipMonitored = false;

  bool written = false;
}

class ModelStore extends TelescopeStore {
  ModelStore(this.check) : super('telescope');

  /// runs on each insert, before the rows count as written
  final void Function(List<IncomingEntry> entries) check;

  bool paused = false;
  Set<String> tags = <String>{};
  bool failNext = false;
  int inserts = 0;

  @override
  Future<void> insert(List<IncomingEntry> entries) async {
    inserts++;
    if (failNext) {
      failNext = false;
      throw StateError('the database is down');
    }
    check(entries);
  }

  @override
  Future<(bool, Set<String>)> state() async => (paused, tags);
}

Future<void> run(int seed, {required bool batchFilter, int cap = 3000}) async {
  Random rng = Random(seed);
  DateTime now = DateTime.utc(2026);
  const Duration maxAge = Duration(seconds: 90);
  Map<String, Fact> facts = <String, Fact>{};
  Set<String> seenWritten = <String>{};
  bool closed = false;
  late Recorder r;

  // the store runs inside the try of the recorder: a failed check there
  // would look like a failed write, so it is kept here
  List<String> broken = <String>[];
  void check(List<IncomingEntry> entries) {
    if (closed) broken.add('a write after close');
    if (r.paused) broken.add('a write while paused');
    for (IncomingEntry e in entries) {
      Fact f = facts[e.uuid]!;
      if (!seenWritten.add(e.uuid)) broken.add('written twice');
      f.written = true;
      bool monitored = f.vip && f.vipMonitored;
      if (!f.keep && !monitored) broken.add('the entry filter rejected it');
      if (batchFilter && !monitored) {
        // its part passed the batch filter: the batch has a kept error
        bool batchHasError = facts.values.any(
          (Fact o) =>
              o.entry.batchId == e.batchId &&
              o.error &&
              (o.keep || (o.vip && o.vipMonitored)),
        );
        if (!batchHasError) broken.add('no batch filter decision');
      }
    }
  }

  ModelStore store = ModelStore(check);
  r = Recorder(
    TelescopeConfig(
      filter: (IncomingEntry e) => e.content['keep'] == true,
      filterBatch: batchFilter
          ? (List<IncomingEntry> b) =>
                b.any((IncomingEntry e) => e.type == EntryType.exception)
          : null,
      maxBufferBytes: cap,
      // the test ticks by hand
      flushInterval: const Duration(hours: 1),
    ),
    store,
    maxBatchAge: maxAge,
    clock: () => now,
  );

  List<String> open = <String>[];
  int next = 0;

  void noteVip() {
    if (!r.monitored.contains('vip')) return;
    for (Fact f in facts.values) {
      if (f.vip && !f.written) f.vipMonitored = true;
    }
  }

  void record(String batch) {
    bool error = rng.nextDouble() < 0.15;
    bool keep = rng.nextDouble() < 0.8;
    bool vip = rng.nextDouble() < 0.2;
    IncomingEntry e = IncomingEntry(
      error ? EntryType.exception : EntryType.log,
      <String, Object?>{'keep': keep},
      batchId: batch,
      tags: <String>[if (vip) 'vip'],
    );
    stateOf(e)
      ..json = '{}'
      ..rawSize = 100
      ..size = 100 + rng.nextInt(300);
    Fact f = Fact(e, keep, vip, error);
    facts[e.uuid] = f;
    noteVip();
    r.add(e);
  }

  for (int step = 0; step < 3000; step++) {
    int op = rng.nextInt(100);
    if (op < 8) {
      String id = 'b${next++}';
      open.add(id);
      r.openBatch(id);
    } else if (op < 45 && open.isNotEmpty) {
      record(open[rng.nextInt(open.length)]);
    } else if (op < 55) {
      // not in an open batch: a finished one, or none
      record(rng.nextBool() && next > 0 ? 'b${rng.nextInt(next)}' : 'none');
    } else if (op < 65 && open.isNotEmpty) {
      r.endBatch(open.removeAt(rng.nextInt(open.length)));
    } else if (op < 78) {
      now = now.add(Duration(seconds: rng.nextInt(50)));
      r.tick();
      await Future<void>.delayed(Duration.zero);
      for (Duration age in r.heldAges) {
        expect(age, lessThan(maxAge), reason: 'a part outlived maxBatchAge');
      }
    } else if (op < 84) {
      String change = rng.nextBool() ? 'monitor' : 'unmonitor';
      if (change == 'monitor') {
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
    } else if (op < 91) {
      store.failNext = true;
    } else {
      await r.flush(held: false);
    }
    expect(broken, isEmpty, reason: 'step $step');
    expect(r.bytes, greaterThanOrEqualTo(0), reason: 'step $step');
    expect(r.bytes, lessThanOrEqualTo(cap), reason: 'step $step');
  }
  // the end: no pause, every batch ends, everything is written
  store.paused = false;
  r.noteState(paused: false);
  await r.close();
  closed = true;
  expect(r.bytes, 0);
  int before = store.inserts;
  record('after');
  await r.flush();
  expect(store.inserts, before, reason: 'a write after close');
  expect(broken, isEmpty);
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
  }
}
