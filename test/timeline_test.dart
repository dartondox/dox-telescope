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
  'start_us': content['start_us'],
  'duration_us': content['duration_us'],
  'sequence': ++_seq,
  'uuid': 'u$_seq',
  'batch_id': 'b',
  'family_hash': familyHash,
  'type': type.slug,
  'content': jsonEncode(<String, Object?>{
    for (MapEntry<String, Object?> e in content.entries)
      if (e.key != 'start_us' && e.key != 'duration_us') e.key: e.value,
  }),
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
        'start_us': t0 + 50,
        'content': '{}',
        'created_at': DateTime.utc(2026).toIso8601String(),
      });
      StoredEntry odd2 = StoredEntry(<String, dynamic>{
        'sequence': 901,
        'uuid': 'a_b_c_',
        'batch_id': 'b',
        'type': 'logs',
        'start_us': t0 + 60,
        'content': '{}',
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
      // root, 2 logs, a group, its 2 runs, 1 query
      expect(anchors, hasLength(7));
      expect(RegExp('class="pane p-').allMatches(html), hasLength(7));
      // one radio for each pane, in one group, plus the "none" radio
      List<String> radios = <String>[
        for (RegExpMatch m in RegExp(
          r'<input type="radio" class="sel" name="span" id="sel-([^"]+)"',
        ).allMatches(html))
          m.group(1)!,
      ];
      expect(radios, hasLength(8));
      expect(radios.first, 'none');
      expect(radios.skip(1).toSet(), anchors.toSet());
      // each radio sits right before its row, and the row before its
      // pane, so one sibling rule serves every row
      for (String id in anchors) {
        expect(
          html,
          matches(
            RegExp(
              '<i class="tgt" id="s-$id"></i><input type="radio" class="sel" '
              'name="span" id="sel-$id"[^>]*><(label|div) class="tr-row[^>]*>'
              '.*?</(label|div)><div class="pane p-$id"',
            ),
          ),
        );
      }
      // no style grows with the rows
      expect(html, isNot(contains('<style>')));
      // the panes dock in the grid of the rows: only the row count
      expect(
        html,
        matches(RegExp(r'<div class="tr-rows" style="--rows:\d+">')),
      );
      expect(RegExp('class="pn-in"').allMatches(html), hasLength(7));
      // each pane: a head that stays, and a body that scrolls
      expect(
        RegExp('<div class="pn-in"><div class="pn-head">').allMatches(html),
        hasLength(7),
      );
      expect(RegExp('<div class="pn-body">').allMatches(html), hasLength(7));
      // each row is the label of its own radio; no row is a link
      List<RegExpMatch> rows = RegExp(
        r'<label class="tr-row d\d r-([A-Za-z0-9_-]+)[^"]*" for="sel-([^"]+)"',
      ).allMatches(html).toList();
      expect(rows, hasLength(6));
      for (RegExpMatch m in rows) {
        expect(m.group(2), m.group(1));
        expect(html, contains('class="pane p-${m.group(1)}"'));
      }
      expect(html, isNot(contains('<a class="tr-row')));
      expect(html, contains('<label class="pn-close" for="sel-none"'));
      // the group bar selects the group
      expect(html, matches(RegExp(r'<label class="tr-track" for="sel-g-')));
      expect(html, contains('id="s-a_b_c_"'));
      expect(html, contains('id="s-a_b_c_-2"'));
      expect(rowIds(html).first, startsWith('0:'));
      // the full entry stays one click away; a pane has a deep link
      expect(html, contains('Open full entry'));
      expect(html, contains('href="#s-a_b_c_"'));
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
      expect(html, contains('Showing 500 rows'));
    });

    test('a long trace keeps its errors and slow spans', () {
      List<StoredEntry> batch = <StoredEntry>[
        root(),
        // one group with more runs than the cap
        for (int i = 0; i < 700; i++)
          entry(EntryType.query, <String, Object?>{
            'sql': 'select 1',
            'start_us': t0 + i,
            'duration_us': 1,
          }, familyHash: 'h'),
        entry(EntryType.query, <String, Object?>{
          'sql': 'select 2',
          'slow': true,
          'start_us': t0 + 800,
          'duration_us': 1,
        }),
        entry(EntryType.exception, <String, Object?>{
          'class': 'Late',
          'start_us': t0 + 900,
        }),
      ];
      String html = TraceExplorer('/t').render(batch);
      // the row of the group has no id here
      expect(rowIds(html), hasLength(TraceExplorer.maxRows - 1));
      expect(rowIds(html), contains('1:${batch.last.uuid}'));
      expect(rowIds(html), contains('1:${batch[batch.length - 2].uuid}'));
    });

    test('a big group with a late failed run does not hide the errors', () {
      List<StoredEntry> batch = <StoredEntry>[
        root(),
        for (int i = 0; i < 600; i++)
          entry(EntryType.query, <String, Object?>{
            'sql': 'select 1',
            'start_us': t0 + i,
            'duration_us': 1,
            if (i == 598) 'slow': true,
            if (i == 599) 'error': 'x',
          }, familyHash: 'h'),
        entry(EntryType.log, <String, Object?>{
          'level': 'error',
          'message': 'late',
          'start_us': t0 + 800,
        }),
        entry(EntryType.exception, <String, Object?>{
          'class': 'Late',
          'start_us': t0 + 900,
        }),
      ];
      String html = TraceExplorer('/t').render(batch);
      List<String> ids = rowIds(html);
      expect(ids, hasLength(TraceExplorer.maxRows - 1));
      expect(ids, contains('2:${batch[600].uuid}')); // the failed run
      expect(ids, contains('2:${batch[599].uuid}')); // the slow run
      expect(ids, contains('1:${batch[601].uuid}'));
      expect(ids, contains('1:${batch.last.uuid}'));
      // the runs stay in their order
      int slow = ids.indexOf('2:${batch[599].uuid}');
      expect(ids.indexOf('2:${batch[600].uuid}'), slow + 1);
    });

    test('a label never ends in half of an emoji', () {
      for (int n = 110; n < 125; n++) {
        String detail = TraceExplorer.labelOf(
          entry(EntryType.log, <String, Object?>{
            'message': '${'x' * n}😀yyyyyyyyyy',
          }),
        ).$2;
        expect(utf8.decode(utf8.encode(detail)), detail);
      }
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

    test('L3: panes are cut, so a big trace stays a small page', () {
      String pad = List<String>.filled(1200, 'name <> ? AND').join(' ');
      List<StoredEntry> batchOf(int n) => <StoredEntry>[
        root(),
        for (int i = 0; i < n; i++)
          entry(EntryType.query, <String, Object?>{
            'sql': 'select * from items where id = $i and $pad',
            'bindings': <String, Object?>{
              for (int b = 0; b < 300; b++) 'p$b': 'value $b',
            },
            'start_us': t0 + i,
            'duration_us': 5,
          }, familyHash: 'h$i'),
      ];
      // warm up, then time 50 rows and 500 rows: the time must grow
      // about with the rows (quadratic work would be ~100 times)
      TraceExplorer('/t').render(batchOf(50));
      Stopwatch small = Stopwatch()..start();
      TraceExplorer('/t').render(batchOf(50));
      small.stop();
      List<StoredEntry> big = batchOf(600);
      Stopwatch w = Stopwatch()..start();
      String html = TraceExplorer('/t').render(big);
      w.stop();
      // 500 rows with a pane each, worst case (12 KB SQL, 300 bindings):
      // about 13 KB a row
      expect(html.length, lessThan(7 * 1024 * 1024), reason: '${html.length}');
      expect(
        w.elapsedMicroseconds,
        lessThan(small.elapsedMicroseconds * 40 + 2000000),
        reason:
            'small ${small.elapsedMilliseconds} ms, big ${w.elapsedMilliseconds} ms',
      );
      expect(html, contains('Cut: the SQL is longer.'));
      expect(html, contains('Open the full entry</a> to see all of it.'));
    });

    test('L6: the group pane cuts its SQL too', () {
      String long =
          'select * from posts where ${List<String>.filled(500, 'a = ?').join(' and ')}';
      StoredEntry q(int at) => entry(EntryType.query, <String, Object?>{
        'sql': long,
        'start_us': t0 + at,
        'duration_us': 10,
      }, familyHash: 'h');
      String html = TraceExplorer('/t')
          .render(<StoredEntry>[root(), q(10), q(20)]);
      expect(RegExp('Cut: the SQL is longer').allMatches(html), hasLength(1));
    });

    test('L3: the runs of a group point to the SQL of the group', () {
      String html = TraceExplorer('/t')
          .render(<StoredEntry>[root(), query(100, 'a'), query(300, 'a')]);
      expect(
        RegExp('<span class="kw">SELECT</span>').allMatches(html),
        hasLength(1),
      );
      expect(html, contains('The same SQL as'));
    });

    test('L5: every label selects a radio of this page', () {
      List<StoredEntry> batch = <StoredEntry>[
        root(),
        for (int i = 0; i < 600; i++)
          entry(EntryType.log, <String, Object?>{'start_us': t0 + i}),
        // past the cap: a group and the slowest query
        query(5000, 'g'),
        query(5100, 'g'),
        query(5200, 'z', took: 4000),
      ];
      for (String f in <String>['', 'queries', 'errors']) {
        String html = TraceExplorer('/t', filter: f).render(batch);
        Set<String> inputs = <String>{
          for (RegExpMatch m in RegExp(
            r'<input type="radio" class="sel" name="span" id="sel-([^"]+)"',
          ).allMatches(html))
            m.group(1)!,
        };
        for (RegExpMatch m in RegExp(r'for="sel-([^"]+)"').allMatches(html)) {
          expect(inputs, contains(m.group(1)), reason: 'filter $f');
        }
      }
      String all = TraceExplorer('/t').render(batch);
      // the N+1 and the slowest flag link to the entry pages instead
      expect(all, contains('href="/t/queries/'));
    });

    test('L6: parallel spans count once; no share is over 100%', () {
      String html = TraceExplorer('/t').render(<StoredEntry>[
        root(),
        query(0, 'a', took: 8000),
        query(0, 'b', took: 8000),
        query(1000, 'c', took: 7000),
      ]);
      expect(
        html,
        contains('Queries <b>8.00 ms</b><span class="dim">80%</span>'),
      );
      expect(html, contains('23.0 ms summed, in parallel'));
      expect(html, contains('App <b>2.00 ms</b><span class="dim">20%</span>'));
      for (RegExpMatch m in RegExp(r'class="dim">(\d+)%').allMatches(html)) {
        expect(int.parse(m.group(1)!), lessThanOrEqualTo(100));
      }
    });
  });
}
