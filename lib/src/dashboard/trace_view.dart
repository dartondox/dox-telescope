import '../entry.dart';
import '../search_query.dart';
import '../store.dart';
import 'code_views.dart';
import 'html.dart';
import 'icons.dart';
import 'timeline.dart';

/// One row of the waterfall: one entry, or a group of the same query.
class TraceRow {
  TraceRow(this.items, {this.depth = 1});

  /// one item, or the members of a group in start order
  final List<TimelineItem> items;

  /// 0 for the root, 1 under it, 2 inside a group
  final int depth;

  TimelineItem get first => items.first;

  bool get isGroup => items.length > 1;

  /// the summed time of the items
  int get totalUs =>
      items.fold(0, (int a, TimelineItem i) => a + (i.durationUs ?? 0));
}

/// The trace explorer of a batch: a header strip, filters, a waterfall
/// with groups, and a details panel. No script: a row is a link to
/// `#s-<id>`; its pane follows a `:target` anchor in the panel. The
/// anchors are `position: fixed` on a wide screen, so a click does not
/// scroll; on a narrow screen they are in the flow and the page scrolls
/// to the open pane.
class TraceExplorer {
  TraceExplorer(
    this.base, {
    this.filter = '',
    this.rootTags = const <String>[],
  });

  final String base;

  /// one of [filters], or empty for all
  final String filter;

  /// the tags of the root entry, for its pane
  final List<String> rootTags;

  /// the most rows drawn, after grouping
  static const int maxRows = 500;

  /// the filter chips: query value and label
  static const List<(String, String)> filters = <(String, String)>[
    ('queries', 'Queries'),
    ('http', 'HTTP'),
    ('redis', 'Redis'),
    ('cache', 'Cache'),
    ('logs', 'Logs'),
    ('errors', 'Errors only'),
    ('slow', 'Slow only'),
  ];

  // ---- data ----

  /// [items] (in start order, no root) as rows: the queries of one shape
  /// that ran two or more times are one group, at the place of the first
  static List<TraceRow> group(List<TimelineItem> items) {
    Map<String, List<TimelineItem>> shapes = <String, List<TimelineItem>>{};
    for (TimelineItem i in items) {
      String? h = i.entry.familyHash;
      if (i.entry.type == EntryType.query && h != null) {
        (shapes[h] ??= <TimelineItem>[]).add(i);
      }
    }
    List<TraceRow> rows = <TraceRow>[];
    Set<String> done = <String>{};
    for (TimelineItem i in items) {
      String? h = i.entry.familyHash;
      List<TimelineItem>? same = h == null || i.entry.type != EntryType.query
          ? null
          : shapes[h];
      if (same != null && same.length > 1) {
        if (done.add(h!)) rows.add(TraceRow(same));
      } else {
        rows.add(TraceRow(<TimelineItem>[i]));
      }
    }
    return rows;
  }

  /// true when [i] is shown with [filter]
  static bool matches(TimelineItem i, String filter) => switch (filter) {
    'queries' => i.entry.type == EntryType.query,
    'http' => i.entry.type == EntryType.httpClient,
    'redis' => i.entry.type == EntryType.redis,
    'cache' => i.entry.type == EntryType.cache,
    'logs' => i.entry.type == EntryType.log,
    'errors' => isError(i.entry),
    'slow' => isSlow(i.entry),
    _ => true,
  };

  static bool isError(StoredEntry e) {
    EntryType? t = e.type;
    Map<String, Object?> c = e.content;
    Object? status = c['status'];
    return t == EntryType.exception ||
        (t == EntryType.log &&
            (c['level'] == 'error' || c['level'] == 'danger')) ||
        (t == EntryType.job && status == 'failed') ||
        (t == EntryType.httpClient &&
            (status == null || (status is num && status >= 400))) ||
        (t == EntryType.request && status is num && status >= 500) ||
        (t != EntryType.job && c['error'] != null);
  }

  static bool isSlow(StoredEntry e) =>
      e.content['slow'] == true ||
      (e.type == EntryType.request &&
          e.content['duration'] is num &&
          (e.content['duration']! as num) >= 1000);

  /// a safe and unique id for [uuid]: letters, digits, `-` and `_` only
  static String idOf(String uuid, Set<String> used) {
    String id = uuid.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    if (id.isEmpty) id = 'x';
    String out = id;
    for (int n = 2; !used.add(out); n++) {
      out = '$id-$n';
    }
    return out;
  }

  // ---- labels ----

  static String _one(Object? v) =>
      (v == null ? '' : '$v').replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _cut(String s, int n) =>
      s.length <= n ? s : '${s.substring(0, n - 1)}…';

  static final RegExp _table = RegExp(
    r'\b(?:from|into|update|join)\s+([`"\[]?[\w.]+[`"\]]?)',
    caseSensitive: false,
  );

  /// the operation, short and in mono, and a muted description
  static (String, String) labelOf(StoredEntry e) {
    Map<String, Object?> c = e.content;
    String s(String k) => _one(c[k]);
    (String, String) out = switch (e.type) {
      EntryType.request => ('${s('method')} ${_path(s('uri'))}', ''),
      EntryType.query => (_sqlOp(s('sql')), s('connection')),
      EntryType.redis => _redis(s('command')),
      EntryType.httpClient => (
        '${s('method')} ${Uri.tryParse(s('url'))?.path ?? s('url')}',
        '${Uri.tryParse(s('url'))?.host ?? ''} ${c['status'] ?? 'failed'}',
      ),
      EntryType.cache => ('cache ${s('type')}', s('key')),
      EntryType.log => ('log ${s('level')}', s('message')),
      EntryType.exception => ('error ${s('class')}', s('message')),
      EntryType.job => (
        c['status'] == 'pending' ? 'dispatch ${s('name')}' : 'job ${s('name')}',
        s('queue'),
      ),
      EntryType.schedule => ('task ${s('name')}', s('expression')),
      EntryType.model => ('model ${s('model')} ${s('action')}', '#${s('key')}'),
      EntryType.mail => ('mail', s('subject')),
      EntryType.view => ('view ${s('name')}', ''),
      EntryType.gate => ('gate ${s('ability')}', s('result')),
      EntryType.notification => ('notify ${s('notification')}', s('channel')),
      _ => ((e.type?.title ?? 'entry').toLowerCase(), s('summary')),
    };
    return (_cut(out.$1.trim(), 60), _cut(out.$2.trim(), 120));
  }

  static String _path(String uri) {
    int q = uri.indexOf('?');
    return q < 0 ? uri : uri.substring(0, q);
  }

  static String _sqlOp(String sql) {
    String verb = sql.split(' ').first.toUpperCase();
    RegExpMatch? m = _table.firstMatch(sql);
    String table = m == null
        ? ''
        : m.group(1)!.replaceAll(RegExp('[`"\\[\\]]'), '');
    return table.isEmpty ? verb : '$verb $table';
  }

  static (String, String) _redis(String command) {
    int space = command.indexOf(' ');
    return space < 0
        ? ('redis ${command.toUpperCase()}', '')
        : (
            'redis ${command.substring(0, space).toUpperCase()}',
            command.substring(space + 1),
          );
  }

  static String _colour(EntryType? t) => switch (t) {
    EntryType.query => 'c-query',
    EntryType.httpClient => 'c-http',
    EntryType.redis => 'c-redis',
    _ => 'c-root',
  };

  static String _pct(double v) => '${v.toStringAsFixed(3)}%';

  // ---- render ----

  String render(List<StoredEntry> batch) {
    List<TimelineItem> items = <TimelineItem>[
      for (StoredEntry e in batch) TimelineItem.of(e),
    ]..sort((TimelineItem a, TimelineItem b) => a.startUs.compareTo(b.startUs));
    if (items.length < 2) {
      return '<section class="card sect" id="timeline"><h2>Trace</h2>'
          '<p class="note">This batch has only one entry, so there is no trace to show.</p></section>';
    }
    TimelineItem? root = TimelineLayout.rootOf(items);
    TimelineLayout layout = TimelineLayout.of(items, root);
    List<TimelineItem> rest = <TimelineItem>[
      for (TimelineItem i in items)
        if (!identical(i, root)) i,
    ];
    List<TraceRow> all = group(rest);
    List<TraceRow> rows = <TraceRow>[
      for (TraceRow r in all)
        if (r.items.any((TimelineItem i) => matches(i, filter))) r,
    ];
    // ids: one for each item and each group
    Set<String> used = <String>{'none'};
    Map<TimelineItem, String> ids = <TimelineItem, String>{
      for (TimelineItem i in items) i: idOf(i.entry.uuid, used),
    };
    Map<TraceRow, String> groupIds = <TraceRow, String>{
      for (TraceRow r in all)
        if (r.isGroup) r: idOf('g-${r.first.entry.uuid}', used),
    };
    int drawn = 0;
    StringBuffer wf = StringBuffer();
    StringBuffer panes = StringBuffer();
    List<String> selectors = <String>[];
    List<(String, String)> openers = <(String, String)>[];
    if (root != null) {
      String id = ids[root]!;
      wf.write(
        _row(root, id, layout, depth: 0, gaps: _gaps(root, rest, layout)),
      );
      panes.write(_pane(root, id, layout, rest, all, ids));
      selectors.add(id);
      drawn++;
    }
    for (TraceRow r in rows) {
      if (drawn >= maxRows) break;
      if (r.isGroup) {
        String gid = groupIds[r]!;
        // expand: a checkbox and its label (no script); a selected child
        // opens it too (a rule in the style of this page)
        wf.write(
          '<div class="tr-group"><input type="checkbox" class="gt" id="t-$gid"'
          '${filter.isNotEmpty ? ' checked' : ''} aria-label="${Html.esc('Show the ${r.items.length} runs')}">',
        );
        wf.write(_groupRow(r, gid, layout));
        panes.write(_groupPane(r, gid, layout, ids));
        selectors.add(gid);
        drawn++;
        wf.write('<div class="kids k-$gid">');
        for (TimelineItem i in r.items) {
          if (drawn >= maxRows) break;
          String id = ids[i]!;
          wf.write(_row(i, id, layout, depth: 2));
          panes.write(_pane(i, id, layout, rest, all, ids));
          selectors.add(id);
          openers.add((id, gid));
          drawn++;
        }
        wf.write('</div></div>');
      } else {
        String id = ids[r.first]!;
        wf.write(_row(r.first, id, layout, depth: 1));
        panes.write(_pane(r.first, id, layout, rest, all, ids));
        selectors.add(id);
        drawn++;
      }
    }
    int total =
        1 +
        all.fold(
          0,
          (int a, TraceRow r) => a + r.items.length + (r.isGroup ? 1 : 0),
        );
    StringBuffer out = StringBuffer(
      '<section class="card trace" id="timeline">',
    );
    // the selected row is marked; one rule for each row of this page
    if (selectors.isNotEmpty) {
      out.write('<style>');
      out.write(
        selectors
            .map((String id) => '.trace:has(#s-$id:target) .r-$id')
            .join(','),
      );
      out.write(
        '{background:var(--accent-soft);box-shadow:inset 3px 0 0 var(--accent)}',
      );
      // a selected run opens its group
      if (openers.isNotEmpty) {
        out.write(
          openers
              .map(
                ((String, String) o) =>
                    '.trace:has(#s-${o.$1}:target) .k-${o.$2}',
              )
              .join(','),
        );
        out.write('{display:block}');
        out.write(
          openers
              .map(
                ((String, String) o) =>
                    '.trace:has(#s-${o.$1}:target) .r-${o.$2} .caret',
              )
              .join(','),
        );
        out.write('{transform:rotate(90deg)}');
      }
      out.write('</style>');
    }
    out.write(_header(items, root, layout, rest));
    out.write(_flags(all, groupIds, ids, root));
    out.write(_filterBar(rest));
    out.write('<div class="tr-main"><div class="tr-wf">');
    out.write(_axis(layout));
    out.write('<div class="tr-rows">');
    out.write('<div class="tr-grid" aria-hidden="true">');
    for (int t in layout.ticks()) {
      out.write('<i style="left:${_pct(t * 100 / layout.totalUs)}"></i>');
    }
    out.write('</div>');
    out.write(wf);
    if (rows.isEmpty) {
      out.write(
        '<p class="note tr-none">No span of this trace matches the filter.</p>',
      );
    }
    out.write('</div>');
    if (drawn >= maxRows && total > maxRows) {
      out.write(
        '<p class="note tr-cut">Showing the first $maxRows rows. '
        'The tabs below list all ${batch.length} entries.</p>',
      );
    }
    out.write('</div><aside class="tr-panel" aria-label="Span details">');
    out.write('<i class="tgt" id="s-none"></i>');
    out.write(panes);
    out.write('<p class="tr-hint">Select a span to see its details here.</p>');
    out.write('</aside></div></section>');
    return out.toString();
  }

  /// the parts of the root that no span covers, as left and width in %
  static List<(double, double)> _gaps(
    TimelineItem root,
    List<TimelineItem> rest,
    TimelineLayout layout,
  ) {
    List<(int, int)> spans = <(int, int)>[
      for (TimelineItem i in rest)
        if (i.isBar)
          (
            (i.startUs - layout.startUs).clamp(0, layout.totalUs),
            (i.startUs - layout.startUs + i.durationUs!).clamp(
              0,
              layout.totalUs,
            ),
          ),
    ]..sort(((int, int) a, (int, int) b) => a.$1.compareTo(b.$1));
    List<(double, double)> gaps = <(double, double)>[];
    int at = 0;
    void gap(int from, int to) {
      double w = (to - from) * 100 / layout.totalUs;
      if (w >= 1) gaps.add((from * 100 / layout.totalUs, w));
    }

    for (var (int s, int e) in spans) {
      if (s > at) gap(at, s);
      if (e > at) at = e;
    }
    if (at < layout.totalUs) gap(at, layout.totalUs);
    return gaps;
  }

  String _header(
    List<TimelineItem> items,
    TimelineItem? root,
    TimelineLayout layout,
    List<TimelineItem> rest,
  ) {
    int total = root?.durationUs ?? layout.totalUs;
    String name = root == null ? 'Batch' : labelOf(root.entry).$1;
    Object? status = root?.entry.content['status'];
    int queries = rest
        .where((TimelineItem i) => i.entry.type == EntryType.query)
        .length;
    int errors = items.where((TimelineItem i) => isError(i.entry)).length;
    Map<String, int> sums = <String, int>{'query': 0, 'http': 0, 'redis': 0};
    for (TimelineItem i in rest) {
      if (!i.isBar) continue;
      String? k = switch (i.entry.type) {
        EntryType.query => 'query',
        EntryType.httpClient => 'http',
        EntryType.redis => 'redis',
        _ => null,
      };
      if (k != null) sums[k] = sums[k]! + i.durationUs!;
    }
    int used = sums.values.fold(0, (int a, int b) => a + b);
    int app = total > used ? total - used : 0;
    int scale = used > total ? used : total;
    StringBuffer out = StringBuffer(
      '<header class="tr-head"><div class="tr-title">',
    );
    out.write('<h2>Trace</h2><code class="tr-name">${Html.esc(name)}</code>');
    if (status is num) out.write(Html.status(status));
    if (status is String) {
      out.write(Html.pill(status, status == 'failed' ? 'err' : 'ok'));
    }
    out.write('</div><dl class="tr-stats">');
    out.write(
      '<div><dt>Duration</dt><dd>${Html.esc(durationText(total))}</dd></div>',
    );
    out.write('<div><dt>Spans</dt><dd>${items.length}</dd></div>');
    out.write('<div><dt>Queries</dt><dd>$queries</dd></div>');
    out.write(
      '<div><dt>Errors</dt><dd${errors > 0 ? ' class="bad"' : ''}>$errors</dd></div>',
    );
    out.write('</dl>');
    out.write(
      '<div class="tr-break"><div class="tr-stack" role="img" aria-label="Where the time went">',
    );
    List<(String, String, int)> parts = <(String, String, int)>[
      ('query', 'Queries', sums['query']!),
      ('http', 'HTTP', sums['http']!),
      ('redis', 'Redis', sums['redis']!),
      ('app', 'App', app),
    ];
    for (var (String k, String label, int us) in parts) {
      if (us == 0) continue;
      out.write(
        '<span class="c-$k" style="width:${_pct(us * 100 / scale)}" '
        'title="${Html.esc('$label ${durationText(us)}')}"></span>',
      );
    }
    out.write('</div><ul class="tr-legend">');
    for (var (String k, String label, int us) in parts) {
      if (us == 0 && k != 'app') continue;
      int pct = total == 0 ? 0 : (us * 100 / total).round();
      out.write(
        '<li><i class="sw c-$k"></i>$label <b>${Html.esc(durationText(us))}</b>'
        '<span class="dim">$pct%</span></li>',
      );
    }
    out.write('<li><i class="tr-dia"></i>Event</li>');
    out.write('</ul></div></header>');
    return out.toString();
  }

  String _flags(
    List<TraceRow> all,
    Map<TraceRow, String> groupIds,
    Map<TimelineItem, String> ids,
    TimelineItem? root,
  ) {
    List<String> flags = <String>[];
    for (TraceRow r in all) {
      if (!r.isGroup) continue;
      flags.add(
        '${Html.pill('N+1', 'warn')}<span>The same query ran <strong>${r.items.length} times</strong> '
        '(${Html.esc(durationText(r.totalUs))}). '
        '<a href="#s-${groupIds[r]}">${Html.esc(labelOf(r.first.entry).$1)} ×${r.items.length}</a></span>',
      );
    }
    TimelineItem? slowest;
    for (TraceRow r in all) {
      for (TimelineItem i in r.items) {
        if (i.isBar &&
            (slowest == null || i.durationUs! > slowest.durationUs!)) {
          slowest = i;
        }
      }
    }
    if (slowest != null) {
      int total = root?.durationUs ?? 0;
      flags.add(
        '${Html.pill('Slowest', 'info')}<span><a href="#s-${ids[slowest]}">'
        '${Html.esc(labelOf(slowest.entry).$1)}</a> took <strong>${Html.esc(durationText(slowest.durationUs!))}</strong>'
        '${total > 0 ? ' (${(slowest.durationUs! * 100 / total).round()}% of the trace)' : ''}</span>',
      );
    }
    if (flags.isEmpty) return '';
    return '<ul class="tr-flags">${flags.map((String f) => '<li>$f</li>').join()}</ul>';
  }

  String _filterBar(List<TimelineItem> rest) {
    Map<String, int> count = <String, int>{
      for (var (String key, _) in filters)
        key: rest.where((TimelineItem i) => matches(i, key)).length,
    };
    StringBuffer out = StringBuffer(
      '<nav class="tr-filters" aria-label="Filter the spans">',
    );
    out.write(_chip('', 'All', rest.length + 1));
    for (var (String key, String label) in filters) {
      int n = count[key]!;
      // a type chip shows when the trace has it; errors and slow only then
      if (n == 0 && key != filter) continue;
      out.write(_chip(key, label, n));
    }
    out.write('</nav>');
    return out.toString();
  }

  String _chip(String key, String label, int n) {
    bool on = key == filter;
    String href = key.isEmpty ? '?#timeline' : '?tl=$key#timeline';
    return '<a class="chip${on ? ' on' : ''}" href="${Html.esc(href)}"'
        '${on ? ' aria-current="true"' : ''}>${Html.esc(label)} <b>$n</b></a>';
  }

  String _axis(TimelineLayout layout) {
    StringBuffer out = StringBuffer(
      '<div class="tr-axis"><span class="tr-lab">Span</span><span class="tr-ticks">',
    );
    List<int> ticks = layout.ticks();
    for (int k = 0; k < ticks.length; k++) {
      String cls = k == 0 ? 'first' : (k == ticks.length - 1 ? 'last' : 'mid');
      out.write(
        '<span class="$cls" style="left:${_pct(ticks[k] * 100 / layout.totalUs)}">'
        '${Html.esc(durationText(ticks[k]))}</span>',
      );
    }
    out.write('</span></div>');
    return out.toString();
  }

  String _title(TimelineItem i, TimelineLayout layout) {
    TimelineSpot s = layout.spot(i);
    var (String op, String desc) = labelOf(i.entry);
    String time = i.isBar
        ? 'starts at +${durationText(s.offsetUs)}, takes ${durationText(i.durationUs!)}'
        : 'at +${durationText(s.offsetUs)}${i.exact ? '' : ' (record time, older version)'}';
    return '$op${desc.isEmpty ? '' : ' $desc'}: $time';
  }

  String _row(
    TimelineItem i,
    String id,
    TimelineLayout layout, {
    required int depth,
    List<(double, double)> gaps = const <(double, double)>[],
  }) {
    StoredEntry e = i.entry;
    var (String op, String desc) = labelOf(e);
    bool err = isError(e);
    bool slow = isSlow(e);
    StringBuffer out = StringBuffer(
      '<a class="tr-row d$depth r-$id${err ? ' err' : ''}${slow ? ' slow' : ''}" '
      'href="#s-$id" title="${Html.esc(_title(i, layout))}">'
      '<span class="tr-lab"><i class="tr-guide"></i>'
      '${Icons.of(e.type ?? EntryType.event)}'
      '<code class="op">${Html.esc(op)}</code>'
      '${desc.isEmpty ? '' : '<span class="desc">${Html.esc(desc)}</span>'}'
      '${err ? '<span class="flag err" title="Error">!</span>' : ''}'
      '${slow ? '<span class="flag slow" title="Slow">slow</span>' : ''}'
      '</span><span class="tr-track">',
    );
    out.write(_mark(i, layout, root: depth == 0, gaps: gaps));
    out.write('</span></a>');
    return out.toString();
  }

  String _mark(
    TimelineItem i,
    TimelineLayout layout, {
    bool root = false,
    List<(double, double)> gaps = const <(double, double)>[],
  }) {
    TimelineSpot s = layout.spot(i);
    StoredEntry e = i.entry;
    StringBuffer out = StringBuffer();
    if (i.isBar) {
      String colour = isSlow(e) && e.type == EntryType.query
          ? 'c-slow'
          : (root && isError(e) ? 'c-root bad' : _colour(e.type));
      out.write(
        '<span class="tr-bar $colour" style="left:${_pct(s.left)};width:${_pct(s.width)}"></span>',
      );
      for (var (double l, double w) in gaps) {
        out.write(
          '<span class="tr-gap" style="left:${_pct(l)};width:${_pct(w)}" title="App time: no span"></span>',
        );
      }
      out.write(
        _label(s.left, s.width, durationText(i.durationUs!), root: root),
      );
    } else {
      String kind = isError(e) ? ' bad' : '';
      out.write(
        '<span class="tr-dia$kind${i.exact ? '' : ' old'}" style="left:${_pct(s.left)}"></span>',
      );
      String word = switch (e.type) {
        EntryType.log => '${e.content['level'] ?? 'log'}',
        EntryType.exception => 'error',
        EntryType.cache => '${e.content['type'] ?? 'cache'}',
        EntryType.job => 'dispatch',
        EntryType.model => '${e.content['action'] ?? 'model'}',
        _ => (e.type?.title ?? '').toLowerCase(),
      };
      out.write(_label(s.left, 0, word, marker: true));
    }
    return out.toString();
  }

  /// a text beside a mark: after it, or before it near the right edge
  static String _label(
    double left,
    double width,
    String text, {
    bool root = false,
    bool marker = false,
  }) {
    double end = left + width;
    String cls = 'tr-dur${marker ? ' mk' : ''}';
    if (root) {
      return '<span class="$cls in" style="right:0%">${Html.esc(text)}</span>';
    }
    return end < 78
        ? '<span class="$cls" style="left:${_pct(end)}">${Html.esc(text)}</span>'
        : '<span class="$cls before" style="right:${_pct(100 - left)}">${Html.esc(text)}</span>';
  }

  String _groupRow(TraceRow r, String gid, TimelineLayout layout) {
    var (String op, String desc) = labelOf(r.first.entry);
    String title =
        '$op ×${r.items.length}: ${durationText(r.totalUs)} in total';
    StringBuffer out = StringBuffer(
      '<div class="tr-row d1 grp r-$gid">'
      '<label class="tr-lab" for="t-$gid" title="${Html.esc('Show or hide the ${r.items.length} runs')}">'
      '<i class="tr-guide"></i><i class="caret" aria-hidden="true"></i>'
      '${Icons.of(EntryType.query)}<code class="op">${Html.esc(op)}</code>'
      '<span class="cnt">×${r.items.length}</span>'
      '${desc.isEmpty ? '' : '<span class="desc">${Html.esc(desc)}</span>'}'
      '<span class="flag nplus" title="The same query ran ${r.items.length} times">N+1</span>'
      '</label><a class="tr-track" href="#s-$gid" title="${Html.esc(title)}">',
    );
    double end = 0;
    double first = 100;
    for (TimelineItem i in r.items) {
      TimelineSpot s = layout.spot(i);
      if (s.left < first) first = s.left;
      if (s.left + s.width > end) end = s.left + s.width;
    }
    out.write(
      '<span class="tr-span" style="left:${_pct(first)};width:${_pct(end - first)}"></span>',
    );
    for (TimelineItem i in r.items) {
      TimelineSpot s = layout.spot(i);
      out.write(
        '<span class="tr-bar ${isSlow(i.entry) ? 'c-slow' : 'c-query'} seg" '
        'style="left:${_pct(s.left)};width:${_pct(s.width)}"></span>',
      );
    }
    out.write(_label(first, end - first, '${durationText(r.totalUs)} total'));
    out.write('</a></div>');
    return out.toString();
  }

  // ---- panes ----

  String _paneHead(
    StoredEntry e,
    String op,
    String desc,
    TimelineLayout layout,
    int? durationUs,
    int offsetUs,
    String fullHref,
  ) {
    double share = durationUs == null ? 0 : durationUs * 100 / layout.totalUs;
    return '<div class="pn-head"><div class="pn-title">'
        '${Icons.of(e.type ?? EntryType.event)}<code class="op">${Html.esc(op)}</code>'
        '<a class="pn-close" href="#s-none" title="Close" aria-label="Close the details">×</a></div>'
        '${desc.isEmpty ? '' : '<p class="pn-desc">${Html.esc(desc)}</p>'}'
        '<dl class="pn-time">'
        '<div><dt>Duration</dt><dd>${durationUs == null ? '<span class="dim">instant</span>' : Html.esc(durationText(durationUs))}</dd></div>'
        '<div><dt>Starts at</dt><dd>+${Html.esc(durationText(offsetUs))}</dd></div>'
        '<div><dt>Share</dt><dd><span class="pn-share"><i style="width:${_pct(share > 100 ? 100 : share)}"></i></span>'
        '${share.round()}%</dd></div></dl>'
        '<a class="btn pn-open" href="${Html.esc(fullHref)}">Open full entry</a></div>';
  }

  String _href(StoredEntry e) => '$base/${e.type?.slug}/${e.uuid}';

  String _pane(
    TimelineItem i,
    String id,
    TimelineLayout layout,
    List<TimelineItem> rest,
    List<TraceRow> all,
    Map<TimelineItem, String> ids,
  ) {
    StoredEntry e = i.entry;
    var (String op, String desc) = labelOf(e);
    TimelineSpot s = layout.spot(i);
    StringBuffer out = StringBuffer(
      '<i class="tgt" id="s-$id"></i><div class="pane">',
    );
    out.write(
      _paneHead(e, op, desc, layout, i.durationUs, s.offsetUs, _href(e)),
    );
    out.write('<div class="pn-body">');
    out.write(_body(e, all, ids));
    out.write('</div></div>');
    return out.toString();
  }

  static String _facts(List<(String, String)> facts) => Html.facts(facts);

  static String _f(Object? v) => v == null || '$v'.isEmpty ? '' : Html.esc(v);

  String _body(
    StoredEntry e,
    List<TraceRow> all,
    Map<TimelineItem, String> ids,
  ) {
    Map<String, Object?> c = e.content;
    switch (e.type) {
      case EntryType.query:
        int same = 0;
        for (TraceRow r in all) {
          if (r.isGroup && r.first.entry.familyHash == e.familyHash) {
            same = r.items.length;
          }
        }
        Object? b = c['bindings'];
        return '${SqlView.render('${c['sql'] ?? ''}')}'
            '${_facts(<(String, String)>[('Connection', _f(c['connection'])), ('Same query in trace', same > 1 ? '<span class="num">$same times</span>' : '1 time')])}'
            '<div class="pn-pills">${c['slow'] == true ? Html.pill('slow', 'warn') : ''}${same > 1 ? Html.pill('duplicate', 'warn') : ''}</div>'
            '${b is Map && b.isNotEmpty ? '<h3>Bindings</h3>${Html.keyValues(b)}' : ''}';
      case EntryType.httpClient:
        Object? h = c['response_headers'];
        Object? rq = c['headers'];
        return (c['url'] == null
                ? ''
                : '<pre class="code pn-url">${Html.esc(c['url'])}</pre>') +
            _facts(<(String, String)>[
              ('Method', _f(c['method'])),
              (
                'Status',
                c['status'] == null
                    ? Html.pill('failed', 'err')
                    : Html.status(c['status']),
              ),
              (
                'Size',
                c['response_size'] == null
                    ? ''
                    : '<span class="num">${Html.esc(c['response_size'])} bytes</span>',
              ),
            ]) +
            (rq is Map && rq.isNotEmpty
                ? '<h3>Request headers</h3>${Html.keyValues(rq)}'
                : '') +
            (h is Map && h.isNotEmpty
                ? '<h3>Response headers</h3>${Html.keyValues(h)}'
                : '');
      case EntryType.redis:
        return '<pre class="code">${Html.esc(c['command'])}</pre>';
      case EntryType.cache:
        return _facts(<(String, String)>[
              ('Action', _f(c['type'])),
              (
                'Key',
                c['key'] == null ? '' : '<code>${Html.esc(c['key'])}</code>',
              ),
              (
                'TTL',
                c['expiration'] == null ? '' : '${Html.esc(c['expiration'])} s',
              ),
            ]) +
            (c['value'] == null
                ? ''
                : '<h3>Value</h3>${JsonView.render(c['value'])}');
      case EntryType.log:
        return '${_facts(<(String, String)>[('Level', _f(c['level'])), ('Source', _f(c['source']))])}'
            '<h3>Message</h3><pre class="code">${Html.esc(c['message'])}</pre>'
            '${c['context'] == null ? '' : '<h3>Context</h3>${JsonView.render(c['context'])}'}';
      case EntryType.exception:
        String trace = '${c['trace'] ?? ''}';
        List<String> app = <String>[
          for (String l in trace.split('\n'))
            if (_isAppFrame(l.trim())) l.trim(),
        ];
        return '${_facts(<(String, String)>[('Class', c['class'] == null ? '' : '<code>${Html.esc(c['class'])}</code>')])}'
            '<h3>Message</h3><pre class="code">${Html.esc(c['message'])}</pre>'
            '<h3>App frames</h3>${TraceView.render(app.take(5).join('\n'))}';
      case EntryType.view:
        Object? data = c['data'];
        return _facts(<(String, String)>[
          (
            'Template',
            c['name'] == null ? '' : '<code>${Html.esc(c['name'])}</code>',
          ),
          ('Data keys', data is List ? Html.esc(data.join(', ')) : _f(data)),
        ]);
      case EntryType.job:
        Object? jobId = c['job_id'];
        String runs = jobId == null
            ? ''
            : '<a href="${Html.esc('$base/jobs?q=${Uri.encodeQueryComponent(SearchQuery.field('job_id', jobId))}')}">See the runs of this job</a>';
        return '${_facts(<(String, String)>[('Job', _f(c['name'])), ('Queue', _f(c['queue'])), ('Status', _f(c['status'])), ('Tries', _f(c['tries']))])}'
            '<p>$runs</p>';
      case EntryType.request:
        return '${_facts(<(String, String)>[('Method', _f(c['method'])), ('Route', c['route'] == null ? '' : '<code>${Html.esc(c['route'])}</code>'), ('Status', Html.status(c['status'])), ('Memory', c['memory'] == null ? '' : '${Html.esc(c['memory'])} MB')])}'
            '${rootTags.isEmpty ? '' : '<h3>Tags</h3><div class="chips">${rootTags.map((String t) => '<span class="chip">${Html.esc(t)}</span>').join()}</div>'}';
      default:
        return _facts(<(String, String)>[
          for (MapEntry<String, Object?> f in c.entries)
            if (f.value != null &&
                f.value is! Map &&
                f.value is! List &&
                f.key != 'start_us' &&
                f.key != 'duration_us')
              (f.key, Html.esc(_cut('${f.value}', 200))),
        ]);
    }
  }

  static bool _isAppFrame(String line) {
    (String, String)? frame = TraceView.parse(line);
    return frame != null &&
        TraceView.kindOf(frame.$2, TraceView.rootPackage) == 'app';
  }

  String _groupPane(
    TraceRow r,
    String gid,
    TimelineLayout layout,
    Map<TimelineItem, String> ids,
  ) {
    var (String op, String desc) = labelOf(r.first.entry);
    TimelineSpot s = layout.spot(r.first);
    StringBuffer out = StringBuffer(
      '<i class="tgt" id="s-$gid"></i><div class="pane">',
    );
    out.write(
      _paneHead(
        r.first.entry,
        '$op ×${r.items.length}',
        desc,
        layout,
        r.totalUs,
        s.offsetUs,
        _href(r.first.entry),
      ),
    );
    int avg = r.totalUs ~/ r.items.length;
    out.write(
      '<div class="pn-body"><p class="pn-n1">${Html.pill('N+1', 'warn')} '
      'The same query ran <strong>${r.items.length} times</strong>, '
      '${Html.esc(durationText(avg))} each on average. One query with <code>IN (…)</code> '
      'or eager loading usually replaces it.</p>',
    );
    out.write(SqlView.render('${r.first.entry.content['sql'] ?? ''}'));
    out.write('<h3>Runs</h3><ol class="pn-runs">');
    for (TimelineItem i in r.items) {
      TimelineSpot si = layout.spot(i);
      out.write(
        '<li><a href="#s-${ids[i]}">+${Html.esc(durationText(si.offsetUs))}</a>'
        '<span class="num">${Html.esc(durationText(i.durationUs ?? 0))}</span></li>',
      );
    }
    out.write('</ol></div></div>');
    return out.toString();
  }
}
