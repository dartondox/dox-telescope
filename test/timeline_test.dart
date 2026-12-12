import 'dart:convert';

import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_telescope/src/dashboard/timeline.dart';
import 'package:dox_telescope/src/dashboard/trace_view.dart';
import 'package:dox_telescope/src/store.dart';
import 'package:dox_telescope/src/telescope.dart' show timesOf;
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
  group('timesOf', () {
    test('a duration gives the start as the end minus it', () {
      DateTime end = DateTime.fromMicrosecondsSinceEpoch(10000000, isUtc: true);
      Map<String, Object?> c = timesOf(EntryType.query, <String, Object?>{
        'time': 2.5,
      }, end);
      expect(c['start_us'], 10000000 - 2500);
      expect(c['duration_us'], 2500);
      Map<String, Object?> log = timesOf(EntryType.log, <String, Object?>{
        'message': 'x',
      }, end);
      expect(log['start_us'], 10000000);
      expect(log.containsKey('duration_us'), isFalse);
      // a map that can not change is copied
      Map<String, Object?> fixed = timesOf(
        EntryType.redis,
        const <String, Object?>{'time': 1},
        end,
      );
      expect(fixed['duration_us'], 1000);
    });

    test('a pending job has no duration', () {
      Map<String, Object?> c = timesOf(EntryType.job, <String, Object?>{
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

  group('TraceExplorer', () {
    const String evil = 'x"onmouseover=alert(1) <script>alert(1)</script>\'';
    int t0 = 1000000;

    StoredEntry root({String status = '200'}) =>
        entry(EntryType.request, <String, Object?>{
          'method': 'GET',
          'uri': '/r',
          'status': int.parse(status),
          'start_us': t0,
          'duration_us': 10000,
        });

    StoredEntry query(int at, String hash, {int took = 100}) =>
        entry(EntryType.query, <String, Object?>{
          'sql': 'select * from posts where id = ?',
          'start_us': t0 + at,
          'duration_us': took,
        }, familyHash: hash);

    /// the ids of the rows, in order
    List<String> rowIds(String html) => <String>[
      for (RegExpMatch m in RegExp(
        r'class="tr-row d(\d) r-([A-Za-z0-9_-]+)',
      ).allMatches(html))
        '${m.group(1)}:${m.group(2)}',
    ];

    test('groups the same query, at the place of the first run', () {
      List<TimelineItem> items = <TimelineItem>[
        for (StoredEntry e in <StoredEntry>[
          query(100, 'a'),
          query(200, 'b'),
          query(300, 'a'),
          entry(EntryType.log, <String, Object?>{'start_us': t0 + 350}),
          query(400, 'a'),
        ])
          TimelineItem.of(e),
      ];
      List<TraceRow> rows = TraceExplorer.group(items);
      expect(rows.map((TraceRow r) => r.items.length), <int>[3, 1, 1]);
      expect(rows.first.totalUs, 300);
      expect(rows[1].first.entry.familyHash, 'b');
      expect(rows[2].first.entry.type, EntryType.log);
    });

    test('one pane for each row, with safe and unique ids', () {
      List<StoredEntry> batch = <StoredEntry>[
        root(),
        query(100, 'a'),
        query(300, 'a'),
        query(500, 'b'),
      ];
      // odd and clashing ids
      StoredEntry odd1 = StoredEntry(<String, dynamic>{
        'sequence': 900,
        'uuid': 'a"b<c>',
        'batch_id': 'b',
        'type': 'logs',
        'content': '{"start_us":${t0 + 50}}',
        'created_at': DateTime.utc(2026).toIso8601String(),
      });
      StoredEntry odd2 = StoredEntry(<String, dynamic>{
        'sequence': 901,
        'uuid': 'a_b_c_',
        'batch_id': 'b',
        'type': 'logs',
        'content': '{"start_us":${t0 + 60}}',
        'created_at': DateTime.utc(2026).toIso8601String(),
      });
      String html = TraceExplorer('/t')
          .render(<StoredEntry>[...batch, odd1, odd2]);
      List<String> anchors = <String>[
        for (RegExpMatch m in RegExp(
          r'class="tgt" id="s-([^"]+)"',
        ).allMatches(html))
          m.group(1)!,
      ];
      expect(anchors.toSet(), hasLength(anchors.length));
      for (String id in anchors) {
        expect(id, matches(RegExp(r'^[A-Za-z0-9_-]+$')));
      }
      // root, 2 logs, a group, its 2 runs, 1 query; and the close anchor
      expect(anchors, hasLength(8));
      expect(anchors, contains('none'));
      expect(RegExp('class="pane"').allMatches(html), hasLength(7));
      // each row links to its own pane
      for (RegExpMatch m in RegExp(
        r'class="tr-row d\d r-([A-Za-z0-9_-]+)[^"]*" href="#s-([^"]+)"',
      ).allMatches(html)) {
        expect(m.group(2), m.group(1));
      }
      expect(html, contains('id="s-a_b_c_"'));
      expect(html, contains('id="s-a_b_c_-2"'));
      expect(rowIds(html).first, startsWith('0:'));
      // a selected run opens its group
      expect(html, contains(':target) .k-g-'));
      // the full entry stays one click away
      expect(html, contains('Open full entry'));
      expect(html, contains('href="#s-none"'));
    });

    test('every pane escapes every field', () {
      Map<String, Object?> content(int at, {int? took}) => <String, Object?>{
        for (String k in <String>[
          'method',
          'uri',
          'route',
          'sql',
          'connection',
          'command',
          'url',
          'type',
          'key',
          'level',
          'message',
          'class',
          'name',
          'queue',
          'model',
          'action',
          'subject',
          'ability',
          'result',
          'summary',
          'notification',
          'channel',
          'expression',
          'source',
        ])
          k: evil,
        'status': evil,
        'bindings': <String, Object?>{evil: evil},
        'headers': <String, Object?>{evil: evil},
        'response_headers': <String, Object?>{evil: evil},
        'context': <String, Object?>{evil: evil},
        'value': evil,
        'data': <Object?>[evil],
        'trace': '#0 $evil ($evil)\n#1 main (package:app/x.dart:1:2)',
        'job_id': evil,
        'start_us': t0 + at,
        'duration_us': ?took,
      };
      List<StoredEntry> batch = <StoredEntry>[
        entry(EntryType.request, content(0, took: 10000)),
        for (EntryType t in EntryType.values)
          if (t != EntryType.request)
            entry(
              t,
              content(100 + t.index, took: t == EntryType.query ? 50 : null),
            ),
      ];
      String html = TraceExplorer('/t', rootTags: <String>[evil]).render(batch);
      expect(html, isNot(contains('<script')));
      expect(html, isNot(contains('"onmouseover')));
      expect(html, isNot(contains("'onmouseover")));
      expect(html, contains('&lt;script&gt;'));
    });

    test('filters show the matching rows and mark the chip', () {
      List<StoredEntry> batch = <StoredEntry>[
        root(),
        query(100, 'a'),
        entry(EntryType.log, <String, Object?>{
          'level': 'error',
          'start_us': t0 + 200,
        }),
        entry(EntryType.redis, <String, Object?>{
          'command': 'GET k',
          'start_us': t0 + 300,
          'duration_us': 10,
        }),
      ];
      String all = TraceExplorer('/t').render(batch);
      expect(rowIds(all), hasLength(4));
      expect(all, contains('href="?tl=errors#timeline"'));
      expect(all, isNot(contains('href="?tl=slow#timeline"')));
      String queries = TraceExplorer('/t', filter: 'queries').render(batch);
      expect(rowIds(queries), hasLength(2));
      expect(queries, contains('class="chip on" href="?tl=queries#timeline"'));
      String errors = TraceExplorer('/t', filter: 'errors').render(batch);
      expect(rowIds(errors).length, 2);
      expect(errors, contains('log error'));
      String slow = TraceExplorer('/t', filter: 'slow').render(batch);
      expect(slow, contains('No span of this trace matches the filter.'));
    });

    test('a batch of one entry says so', () {
      expect(
        TraceExplorer('/t').render(<StoredEntry>[root()]),
        contains('only one entry'),
      );
    });

    test('a long trace is cut after grouping, with a note', () {
      List<StoredEntry> batch = <StoredEntry>[
        root(),
        for (int i = 0; i < 600; i++)
          entry(EntryType.log, <String, Object?>{'start_us': t0 + i}),
      ];
      String html = TraceExplorer('/t').render(batch);
      expect(rowIds(html), hasLength(TraceExplorer.maxRows));
      expect(html, contains('Showing the first 500 rows'));
    });

    test('a dispatched job links to its runs; the root shows app time', () {
      String html = TraceExplorer('/t').render(<StoredEntry>[
        root(),
        query(1000, 'a', took: 1000),
        entry(EntryType.job, <String, Object?>{
          'name': 'Send',
          'status': 'pending',
          'job_id': 'j1',
          'start_us': t0 + 5000,
        }),
      ]);
      expect(html, contains('href="/t/jobs?q=job_id%3Aj1"'));
      expect(html, contains('dispatch Send'));
      // the root has gaps before and after the query
      expect(RegExp('class="tr-gap"').allMatches(html), hasLength(2));
      expect(html, contains('left:0.000%;width:10.000%'));
    });
  });
}
