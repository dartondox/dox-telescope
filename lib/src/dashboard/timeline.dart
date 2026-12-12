import '../entry.dart';
import '../search_query.dart';
import '../store.dart';
import 'html.dart';
import 'icons.dart';

/// One entry on the timeline, in microseconds.
class TimelineItem {
  const TimelineItem({
    required this.entry,
    required this.startUs,
    this.durationUs,
    this.exact = true,
  });

  /// [entry] with its stored times; an old row without them uses its
  /// `created_at` and is a marker
  factory TimelineItem.of(StoredEntry entry) {
    Object? start = entry.content['start_us'];
    Object? duration = entry.content['duration_us'];
    if (start is num) {
      return TimelineItem(
        entry: entry,
        startUs: start.toInt(),
        durationUs: duration is num ? duration.toInt() : null,
      );
    }
    return TimelineItem(
      entry: entry,
      startUs: entry.createdAt?.microsecondsSinceEpoch ?? 0,
      exact: false,
    );
  }

  final StoredEntry entry;

  /// the start, microseconds since the epoch
  final int startUs;

  /// null for a point in time (a marker)
  final int? durationUs;

  /// false for an old row: its time is when it was recorded
  final bool exact;

  // ponytail: no span ids yet, every row sits under the root; a
  // parentUuid here would let rows nest later
  bool get isBar => durationUs != null;
}

/// The place of one row on the track, in percent of the track.
class TimelineSpot {
  const TimelineSpot(this.left, this.width, this.offsetUs);

  /// from the left edge of the track, 0 to 100
  final double left;

  /// 0 for a marker; at least [TimelineLayout.minWidth] for a bar
  final double width;

  /// the start, from the start of the root (clamped to the root)
  final int offsetUs;
}

/// The maths of the timeline: the root span, the place of each row, the
/// ticks of the axis. No HTML.
class TimelineLayout {
  TimelineLayout(this.startUs, int totalUs)
    : totalUs = totalUs < 1 ? 1 : totalUs;

  /// the root (request, job or task) of [items], or null
  static TimelineItem? rootOf(List<TimelineItem> items) {
    for (TimelineItem i in items) {
      EntryType? t = i.entry.type;
      if (i.isBar &&
          (t == EntryType.request ||
              t == EntryType.schedule ||
              t == EntryType.job)) {
        return i;
      }
    }
    return null;
  }

  /// the span of the root, or of all the items when there is no root
  factory TimelineLayout.of(List<TimelineItem> items, TimelineItem? root) {
    if (root != null) return TimelineLayout(root.startUs, root.durationUs!);
    if (items.isEmpty) return TimelineLayout(0, 1);
    int first = items.first.startUs;
    int last = first;
    for (TimelineItem i in items) {
      if (i.startUs < first) first = i.startUs;
      int end = i.startUs + (i.durationUs ?? 0);
      if (end > last) last = end;
    }
    return TimelineLayout(first, last - first);
  }

  /// the smallest width of a bar, in percent, so a short one shows
  static const double minWidth = 0.4;

  final int startUs;

  /// the length of the track, at least 1
  final int totalUs;

  /// the place of [item]; a start before the root or an end after it
  /// (clock rounding) is clamped to the track
  TimelineSpot spot(TimelineItem item) {
    int offset = (item.startUs - startUs).clamp(0, totalUs);
    double left = offset * 100 / totalUs;
    int? duration = item.durationUs;
    if (duration == null) return TimelineSpot(left, 0, offset);
    int end = (item.startUs - startUs + duration).clamp(offset, totalUs);
    double width = (end - offset) * 100 / totalUs;
    if (width < minWidth) {
      width = minWidth;
      if (left + width > 100) left = 100 - width;
    }
    return TimelineSpot(left, width, offset);
  }

  /// the ticks of the axis: 0, round steps, and the total when it is not
  /// too close to the last step. Microseconds.
  List<int> ticks({int most = 5}) {
    double raw = totalUs / most;
    double magnitude = 1;
    while (magnitude * 10 <= raw) {
      magnitude *= 10;
    }
    double step = magnitude;
    for (double f in <double>[1, 2, 5, 10]) {
      if (magnitude * f >= raw) {
        step = magnitude * f;
        break;
      }
    }
    int s = step.round() < 1 ? 1 : step.round();
    List<int> out = <int>[];
    for (int t = 0; t < totalUs; t += s) {
      out.add(t);
    }
    // the total, unless the last step is too close to it to read
    if (out.length > 1 && totalUs - out.last < s * 0.6) out.removeLast();
    out.add(totalUs);
    if (out.first != 0) out.insert(0, 0);
    return out;
  }
}

/// A duration in microseconds as short text: `850 µs`, `12.4 ms`, `1.20 s`.
String durationText(int us) {
  if (us == 0) return '0';
  if (us < 1000) return '$us µs';
  double ms = us / 1000;
  if (ms < 10) return '${ms.toStringAsFixed(2)} ms';
  if (ms < 100) return '${ms.toStringAsFixed(1)} ms';
  if (ms < 1000) return '${ms.round()} ms';
  return '${(ms / 1000).toStringAsFixed(2)} s';
}

/// The timeline card of a batch: a summary, the problems, a legend and
/// a waterfall with one row for each entry. No script: the rows are
/// links, the exact times are in `title`.
class TimelineView {
  TimelineView(this.base);

  final String base;

  /// the most rows drawn
  static const int maxRows = 500;

  /// the colour class of a bar of [type]; markers have none
  static String colourOf(EntryType? type) => switch (type) {
    EntryType.query => 'c-query',
    EntryType.httpClient => 'c-http',
    EntryType.redis => 'c-redis',
    _ => 'c-root',
  };

  String render(List<StoredEntry> batch) {
    List<TimelineItem> items = <TimelineItem>[
      for (StoredEntry e in batch) TimelineItem.of(e),
    ]..sort((TimelineItem a, TimelineItem b) => a.startUs.compareTo(b.startUs));
    TimelineItem? root = TimelineLayout.rootOf(items);
    if (items.length < 2) {
      return _card(
        '<p class="note">This batch has only one entry, so there is no timeline to show.</p>',
      );
    }
    TimelineLayout layout = TimelineLayout.of(items, root);
    // the root first, then the rest in start order
    List<TimelineItem> rows = <TimelineItem>[
      ?root,
      for (TimelineItem i in items)
        if (!identical(i, root)) i,
    ];
    StringBuffer out = StringBuffer();
    out.write(_summary(items, root, layout));
    out.write(_legend(items));
    out.write('<div class="tl-scroll"><div class="tl">');
    out.write(_axis(layout));
    out.write('<div class="tl-body">');
    out.write('<div class="tl-grid" aria-hidden="true">');
    for (int t in layout.ticks()) {
      out.write('<i style="left:${_pct(t * 100 / layout.totalUs)}"></i>');
    }
    out.write('</div>');
    for (TimelineItem i in rows.take(maxRows)) {
      out.write(_row(i, layout, identical(i, root)));
    }
    out.write('</div></div></div>');
    if (rows.length > maxRows) {
      out.write(
        '<p class="note tl-cut">Showing the first $maxRows of ${rows.length} entries. '
        'The tabs below list all of them.</p>',
      );
    }
    return _card(out.toString());
  }

  static String _card(String body) =>
      '<section class="card sect" id="timeline"><h2>Timeline</h2>$body</section>';

  static String _pct(double v) => '${v.toStringAsFixed(3)}%';

  /// total time, where it went, and the plain problems
  String _summary(
    List<TimelineItem> items,
    TimelineItem? root,
    TimelineLayout layout,
  ) {
    int total = root?.durationUs ?? layout.totalUs;
    Map<String, (int, int)> sums = <String, (int, int)>{
      'query': (0, 0),
      'http': (0, 0),
      'redis': (0, 0),
    };
    String? keyOf(EntryType? t) => switch (t) {
      EntryType.query => 'query',
      EntryType.httpClient => 'http',
      EntryType.redis => 'redis',
      _ => null,
    };
    TimelineItem? slowest;
    for (TimelineItem i in items) {
      if (identical(i, root) || !i.isBar) continue;
      String? k = keyOf(i.entry.type);
      if (k != null) {
        var (int us, int n) = sums[k]!;
        sums[k] = (us + i.durationUs!, n + 1);
      }
      if (slowest == null || i.durationUs! > slowest.durationUs!) slowest = i;
    }
    int used = sums.values.fold(0, (int a, (int, int) b) => a + b.$1);
    int app = total - used < 0 ? 0 : total - used;
    // overlapping calls can add up to more than the total
    int scale = used > total ? used : total;
    StringBuffer out = StringBuffer('<div class="tl-sum">');
    out.write(
      '<div class="tl-stack" role="img" aria-label="Where the time went">',
    );
    for (var (String k, String label) in <(String, String)>[
      ('query', 'Queries'),
      ('http', 'HTTP calls'),
      ('redis', 'Redis'),
    ]) {
      int us = sums[k]!.$1;
      if (us == 0) continue;
      out.write(
        '<span class="c-$k" style="width:${_pct(us * 100 / scale)}" '
        'title="${Html.esc('$label ${durationText(us)}')}"></span>',
      );
    }
    if (app > 0) {
      out.write(
        '<span class="c-app" style="width:${_pct(app * 100 / scale)}" '
        'title="${Html.esc('App ${durationText(app)}')}"></span>',
      );
    }
    out.write('</div><dl class="tl-figs">');
    out.write('<div><dt>Total</dt><dd>${durationText(total)}</dd></div>');
    for (var (String k, String label) in <(String, String)>[
      ('query', 'Queries'),
      ('http', 'HTTP calls'),
      ('redis', 'Redis'),
    ]) {
      var (int us, int n) = sums[k]!;
      if (n == 0) continue;
      out.write(
        '<div><dt><i class="sw c-$k"></i>$label</dt>'
        '<dd>${durationText(us)} <span class="dim">· $n</span></dd></div>',
      );
    }
    out.write(
      '<div><dt><i class="sw c-app"></i>App</dt><dd>${durationText(app)}</dd></div>',
    );
    out.write('</dl>');
    List<String> flags = <String>[];
    Map<String, List<TimelineItem>> same = <String, List<TimelineItem>>{};
    for (TimelineItem i in items) {
      String? h = i.entry.familyHash;
      if (i.entry.type == EntryType.query && h != null) {
        (same[h] ??= <TimelineItem>[]).add(i);
      }
    }
    for (List<TimelineItem> group in same.values) {
      if (group.length < 2) continue;
      int us = group.fold(
        0,
        (int a, TimelineItem b) => a + (b.durationUs ?? 0),
      );
      flags.add(
        '${Html.pill('N+1', 'warn')}<span>The same query ran <strong>${group.length} times</strong> '
        '(${durationText(us)}): <code>${Html.esc(_cut(_oneLine(group.first.entry.content['sql']), 90))}</code></span>',
      );
    }
    if (slowest != null) {
      flags.add(
        '${Html.pill('Slowest', 'info')}<span><a href="${Html.esc(_link(slowest.entry))}">'
        '${Html.esc(labelOf(slowest.entry))}</a> took <strong>${durationText(slowest.durationUs!)}</strong>'
        '${total > 0 ? ' (${(slowest.durationUs! * 100 / total).round()}% of the total)' : ''}</span>',
      );
    }
    if (flags.isNotEmpty) {
      out.write('<ul class="tl-flags">');
      for (String f in flags) {
        out.write('<li>$f</li>');
      }
      out.write('</ul>');
    }
    out.write('</div>');
    return out.toString();
  }

  String _legend(List<TimelineItem> items) {
    Set<String> seen = <String>{
      for (TimelineItem i in items)
        i.isBar ? colourOf(i.entry.type) : (_isError(i) ? 'err' : 'mark'),
    };
    StringBuffer out = StringBuffer('<ul class="tl-legend">');
    for (var (String key, String label) in <(String, String)>[
      ('c-root', 'Request, job or task'),
      ('c-query', 'Query'),
      ('c-http', 'HTTP call'),
      ('c-redis', 'Redis'),
      ('mark', 'Event (no duration)'),
      ('err', 'Error'),
    ]) {
      if (!seen.contains(key)) continue;
      String sw = key == 'mark' || key == 'err'
          ? '<i class="tl-dia${key == 'err' ? ' err' : ''}"></i>'
          : '<i class="sw $key"></i>';
      out.write('<li>$sw$label</li>');
    }
    out.write('</ul>');
    return out.toString();
  }

  String _axis(TimelineLayout layout) {
    StringBuffer out = StringBuffer(
      '<div class="tl-head"><div class="tl-lab">Entry</div><div class="tl-axis">',
    );
    List<int> ticks = layout.ticks();
    for (int k = 0; k < ticks.length; k++) {
      int t = ticks[k];
      double left = t * 100 / layout.totalUs;
      // the first tick hangs right, the last one left, the rest center
      String cls = k == 0 ? 'first' : (k == ticks.length - 1 ? 'last' : '');
      out.write(
        '<span class="$cls" style="left:${_pct(left)}">${Html.esc(durationText(t))}</span>',
      );
    }
    out.write('</div></div>');
    return out.toString();
  }

  static bool _isError(TimelineItem i) {
    EntryType? t = i.entry.type;
    Object? level = i.entry.content['level'];
    Object? status = i.entry.content['status'];
    return t == EntryType.exception ||
        (t == EntryType.log && (level == 'error' || level == 'danger')) ||
        (t == EntryType.job && status == 'failed') ||
        (i.entry.content['error'] != null && t != EntryType.job) ||
        (status is num && status >= 500);
  }

  String _row(TimelineItem i, TimelineLayout layout, bool isRoot) {
    TimelineSpot s = layout.spot(i);
    StoredEntry e = i.entry;
    bool slow = e.type == EntryType.query && e.content['slow'] == true;
    bool err = _isError(i);
    String label = labelOf(e);
    String time = i.isBar
        ? 'starts at +${durationText(s.offsetUs)}, takes ${durationText(i.durationUs!)}'
        : 'at +${durationText(s.offsetUs)}${i.exact ? '' : ' (recorded time; this entry is from an older version)'}';
    String href = _link(e);
    StringBuffer out = StringBuffer(
      '<a class="tl-row${isRoot ? ' root' : ''}" href="${Html.esc(href)}" '
      'title="${Html.esc('$label: $time')}">'
      '<span class="tl-lab">${Icons.of(e.type ?? EntryType.event)}'
      '<span class="cut">${Html.esc(label)}</span>'
      '${slow ? Html.pill('slow', 'warn') : ''}'
      '${err ? Html.pill('error', 'err') : ''}</span>'
      '<span class="tl-track">',
    );
    if (i.isBar) {
      String colour = slow
          ? 'c-slow'
          : (err && isRoot ? 'c-root err' : colourOf(e.type));
      out.write(
        '<span class="tl-bar $colour" style="left:${_pct(s.left)};width:${_pct(s.width)}"></span>',
      );
      double end = s.left + s.width;
      // the text goes after the bar, or before it near the right edge
      out.write(
        end < 82
            ? '<span class="tl-dur" style="left:${_pct(end)}">${Html.esc(durationText(i.durationUs!))}</span>'
            : '<span class="tl-dur in" style="right:${_pct(100 - (isRoot ? 100 : s.left))}">${Html.esc(durationText(i.durationUs!))}</span>',
      );
    } else {
      out.write(
        '<span class="tl-dia${err ? ' err' : ''}${i.exact ? '' : ' old'}" style="left:${_pct(s.left)}"></span>',
      );
    }
    out.write('</span></a>');
    return out.toString();
  }

  /// the page of [e]; a dispatched job links to the search for its runs
  String _link(StoredEntry e) {
    Object? jobId = e.content['job_id'];
    if (e.type == EntryType.job &&
        e.content['status'] == 'pending' &&
        jobId != null) {
      return '$base/jobs?q=${Uri.encodeQueryComponent(SearchQuery.field('job_id', jobId))}';
    }
    return '$base/${e.type?.slug}/${e.uuid}';
  }

  static String _oneLine(Object? v) =>
      (v == null ? '' : '$v').replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _cut(String s, int n) =>
      s.length <= n ? s : '${s.substring(0, n - 1)}…';

  static final RegExp _table = RegExp(
    r'\b(?:from|into|update|join)\s+([`"\[]?[\w.]+[`"\]]?)',
    caseSensitive: false,
  );

  /// a short label: `GET /path`, `SELECT users`, `GET key`, `error: text`
  static String labelOf(StoredEntry e) {
    Map<String, Object?> c = e.content;
    String s(String k) => _oneLine(c[k]);
    String label = switch (e.type) {
      EntryType.request => '${s('method')} ${s('uri')}',
      EntryType.query => _sqlLabel(s('sql')),
      EntryType.redis => s('command'),
      EntryType.httpClient => '${s('method')} ${_hostPath(s('url'))}',
      EntryType.log => '${s('level')}: ${s('message')}',
      EntryType.exception => '${s('class')}: ${s('message')}',
      EntryType.job =>
        c['status'] == 'pending' ? 'dispatch ${s('name')}' : s('name'),
      EntryType.schedule => s('name'),
      EntryType.model => '${s('model')} ${s('action')}',
      EntryType.cache => '${s('type')} ${s('key')}',
      EntryType.mail => 'mail: ${s('subject')}',
      EntryType.view => 'view ${s('name')}',
      EntryType.gate => '${s('ability')}: ${s('result')}',
      _ => s('summary'),
    };
    label = label.trim();
    return _cut(label.isEmpty ? (e.type?.title ?? 'Entry') : label, 80);
  }

  static String _sqlLabel(String sql) {
    String verb = sql.split(' ').first.toUpperCase();
    RegExpMatch? m = _table.firstMatch(sql);
    String table = m == null
        ? ''
        : m.group(1)!.replaceAll(RegExp('[`"\\[\\]]'), '');
    return table.isEmpty ? verb : '$verb $table';
  }

  static String _hostPath(String url) {
    Uri? u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return url;
    return '${u.host}${u.path}';
  }
}
