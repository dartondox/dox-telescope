import 'dart:convert';

import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/dashboard/timeline.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/telescope.dart' show withTimes;
import 'package:test/test.dart';

int _seq = 0;

StoredEntry entry(
  EntryType type,
  Map<String, Object?> content, {
  DateTime? createdAt,
  String? familyHash,
}) => StoredEntry(<String, dynamic>{
  'sequence': ++_seq,
  'uuid': 'u$_seq',
  'batch_id': 'b',
  'family_hash': familyHash,
  'type': type.slug,
  'content': jsonEncode(content),
  'created_at': (createdAt ?? DateTime.utc(2026)).toIso8601String(),
});

TimelineItem bar(int start, int? duration, [EntryType t = EntryType.query]) =>
    TimelineItem(
      entry: entry(t, <String, Object?>{}),
      startUs: start,
      durationUs: duration,
    );

void main() {
  group('withTimes', () {
    test('a duration gives the start as the end minus it', () {
      DateTime end = DateTime.fromMicrosecondsSinceEpoch(10000000, isUtc: true);
      Map<String, Object?> c = withTimes(EntryType.query, <String, Object?>{
        'time': 2.5,
      }, end);
      expect(c['start_us'], 10000000 - 2500);
      expect(c['duration_us'], 2500);
      Map<String, Object?> log = withTimes(EntryType.log, <String, Object?>{
        'message': 'x',
      }, end);
      expect(log['start_us'], 10000000);
      expect(log.containsKey('duration_us'), isFalse);
      // a map that can not change is copied
      Map<String, Object?> fixed = withTimes(
        EntryType.redis,
        const <String, Object?>{'time': 1},
        end,
      );
      expect(fixed['duration_us'], 1000);
    });

    test('a pending job has no duration', () {
      Map<String, Object?> c = withTimes(EntryType.job, <String, Object?>{
        'status': 'pending',
        'duration': null,
      }, DateTime.utc(2026));
      expect(c.containsKey('duration_us'), isFalse);
    });
  });

  group('TimelineLayout', () {
    test('places bars in percent of the root', () {
      TimelineLayout l = TimelineLayout(1000, 10000);
      TimelineSpot s = l.spot(bar(3500, 2000));
      expect(s.left, closeTo(25, 1e-9));
      expect(s.width, closeTo(20, 1e-9));
      expect(s.offsetUs, 2500);
      TimelineSpot m = l.spot(bar(6000, null, EntryType.log));
      expect(m.left, closeTo(50, 1e-9));
      expect(m.width, 0);
    });

    test('a short bar gets the minimum width, inside the track', () {
      TimelineLayout l = TimelineLayout(0, 1000000);
      expect(l.spot(bar(10, 1)).width, TimelineLayout.minWidth);
      TimelineSpot end = l.spot(bar(1000000, 1));
      expect(end.left + end.width, closeTo(100, 1e-9));
    });

    test('clock rounding is clamped to the root', () {
      TimelineLayout l = TimelineLayout(1000, 1000);
      TimelineSpot early = l.spot(bar(900, 300));
      expect(early.left, 0);
      expect(early.width, closeTo(20, 1e-9));
      TimelineSpot late = l.spot(bar(1800, 900));
      expect(late.left + late.width, closeTo(100, 1e-9));
      TimelineSpot after = l.spot(bar(5000, null, EntryType.log));
      expect(after.left, 100);
    });

    test('a root of zero time still draws', () {
      TimelineLayout l = TimelineLayout(5, 0);
      expect(l.totalUs, 1);
      expect(l.spot(bar(5, 0)).width, greaterThan(0));
      expect(l.ticks(), <int>[0, 1]);
    });

    test('ticks are round, start at 0 and end at the total', () {
      expect(TimelineLayout(0, 65600).ticks(), <int>[0, 20000, 40000, 65600]);
      expect(TimelineLayout(0, 100000).ticks(), <int>[
        0,
        20000,
        40000,
        60000,
        80000,
        100000,
      ]);
      expect(TimelineLayout(0, 7).ticks(), <int>[0, 2, 4, 7]);
      List<int> big = TimelineLayout(0, 123456789).ticks();
      expect(big.first, 0);
      expect(big.last, 123456789);
      expect(big.length, lessThanOrEqualTo(7));
    });

    test('the root is the request, job or task with a duration', () {
      TimelineItem q = bar(0, 10);
      TimelineItem r = bar(0, 100, EntryType.request);
      expect(TimelineLayout.rootOf(<TimelineItem>[q, r]), same(r));
      expect(TimelineLayout.rootOf(<TimelineItem>[q]), isNull);
      // with no root: the span of all items
      TimelineLayout l = TimelineLayout.of(<TimelineItem>[
        bar(100, 50),
        bar(400, null, EntryType.log),
      ], null);
      expect(l.startUs, 100);
      expect(l.totalUs, 300);
    });

    test('an old row without times is a marker at created_at', () {
      DateTime at = DateTime.utc(2026, 1, 1, 0, 0, 1);
      TimelineItem old = TimelineItem.of(
        entry(EntryType.query, <String, Object?>{'time': 3}, createdAt: at),
      );
      expect(old.exact, isFalse);
      expect(old.isBar, isFalse);
      expect(old.startUs, at.microsecondsSinceEpoch);
    });
  });

  group('TimelineView', () {
    const String evil = '<script>"x\'';

    test('rows in start order, root first, labels and titles escaped', () {
      int t0 = 1000000;
      List<StoredEntry> batch = <StoredEntry>[
        entry(EntryType.log, <String, Object?>{
          'level': 'info',
          'message': evil,
          'start_us': t0 + 5000,
        }),
        entry(EntryType.query, <String, Object?>{
          'sql': 'select * from "$evil" where id = ?',
          'start_us': t0 + 1000,
          'duration_us': 2000,
        }, familyHash: 'h'),
        entry(EntryType.query, <String, Object?>{
          'sql': 'select * from "$evil" where id = ?',
          'start_us': t0 + 3000,
          'duration_us': 1000,
          'slow': true,
        }, familyHash: 'h'),
        entry(EntryType.request, <String, Object?>{
          'method': 'GET',
          'uri': '/$evil',
          'status': 500,
          'start_us': t0,
          'duration_us': 10000,
        }),
      ];
      String html = TimelineView('/telescope').render(batch);
      expect(html, isNot(contains('<script')));
      expect(html, isNot(contains('"x')));
      List<String> order = <String>[
        for (RegExpMatch m in RegExp(
          r'class="tl-row[^"]*" href="/telescope/([a-z-]+)/u\d+"',
        ).allMatches(html))
          m.group(1)!,
      ];
      expect(order, <String>['requests', 'queries', 'queries', 'logs']);
      expect(html, contains('left:10.000%;width:20.000%'));
      expect(html, contains('left:30.000%;width:10.000%'));
      expect(html, contains('style="left:50.000%"'));
      expect(html, contains('c-slow'));
      expect(html, contains('N+1'));
      expect(html, contains('ran <strong>2 times</strong>'));
      expect(html, contains('starts at +1.00 ms, takes 2.00 ms'));
    });

    test('a batch of one entry says so', () {
      String html = TimelineView('/t').render(<StoredEntry>[
        entry(EntryType.request, <String, Object?>{'start_us': 1}),
      ]);
      expect(html, contains('only one entry'));
    });

    test('a long batch is cut, with a note', () {
      List<StoredEntry> batch = <StoredEntry>[
        entry(EntryType.request, <String, Object?>{
          'start_us': 0,
          'duration_us': 1000000,
        }),
        for (int i = 0; i < 600; i++)
          entry(EntryType.log, <String, Object?>{'start_us': i}),
      ];
      String html = TimelineView('/t').render(batch);
      expect(
        RegExp('class="tl-row').allMatches(html),
        hasLength(TimelineView.maxRows),
      );
      expect(html, contains('Showing the first 500 of 601 entries'));
    });

    test('a dispatched job links to its runs', () {
      String html = TimelineView('/t').render(<StoredEntry>[
        entry(EntryType.request, <String, Object?>{
          'start_us': 0,
          'duration_us': 100,
        }),
        entry(EntryType.job, <String, Object?>{
          'name': 'Send',
          'status': 'pending',
          'job_id': 'j1',
          'start_us': 50,
        }),
      ]);
      expect(html, contains('href="/t/jobs?q=job_id%3Aj1"'));
      expect(html, contains('dispatch Send'));
    });
  });
}
