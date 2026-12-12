import '../entry.dart';
import '../search_query.dart';
import '../store.dart';
import '../telescope.dart';
import 'code_views.dart';
import 'html.dart';
import 'icons.dart';
import 'timeline.dart';
import 'trace_view.dart';

/// One column of a list: its head, its cell (markup) and its class.
class Column {
  const Column(this.head, this.cell, {this.cls = ''});

  final String head;
  final String Function(StoredEntry e) cell;
  final String cls;
}

/// The HTML of each dashboard page. Every entry value goes through
/// `Html.esc` (or a helper that calls it).
class Views {
  Views(
    this.base, {
    DateTime? now,
    this.counts = const <String, int>{},
    this.paused = false,
    this.live = false,
    this.theme = '',
    this.here = '',
    this.traceFilter = '',
    this.from = '',
  }) : now = now ?? DateTime.now().toUtc();

  /// the list address that the links of this page carry (`?from=`): on a
  /// list page the list itself, on a detail page the list it came from
  final String from;

  String get _fromQuery =>
      from.isEmpty ? '' : '?from=${Uri.encodeQueryComponent(from)}';

  /// the span filter of the trace (`?tl=`), one of `TraceExplorer.filters`
  final String traceFilter;

  /// the theme of the cookie: `light`, `dark`, or empty for the system
  final String theme;

  /// the path and query of this page, for the theme links to come back
  final String here;

  /// the dashboard path, like `/telescope`
  final String base;
  final DateTime now;

  /// the number of entries of each type, by slug
  final Map<String, int> counts;
  final bool paused;

  /// the list refreshes itself (`?live=1`)
  final bool live;

  // ---- small parts ----

  static String _s(Object? v) => v == null ? '' : '$v';

  String link(StoredEntry e) => '$base/${e.type?.slug}/${e.uuid}$_fromQuery';

  /// `12s ago`, with the time in UTC in the title
  String when(DateTime? t) {
    if (t == null) return '';
    Duration d = now.difference(t);
    String rel = d.inSeconds < 5
        ? 'just now'
        : d.inSeconds < 60
        ? '${d.inSeconds}s ago'
        : d.inMinutes < 60
        ? '${d.inMinutes}m ago'
        : d.inHours < 24
        ? '${d.inHours}h ago'
        : '${d.inDays}d ago';
    return '<time class="num" datetime="${Html.esc(t.toIso8601String())}" '
        'title="${Html.esc(_abs(t))}">${Html.esc(rel)}</time>';
  }

  static String _abs(DateTime t) {
    String s = t.toIso8601String();
    return '${s.substring(0, 10)} ${s.substring(11, 19)} UTC';
  }

  static String ms(Object? v) {
    num? n = v is num ? v : num.tryParse(_s(v));
    if (n == null) return '';
    String text = n >= 1000
        ? '${(n / 1000).toStringAsFixed(2)} s'
        : n >= 100
        ? '${n.round()} ms'
        : '${n.toStringAsFixed(n >= 10 ? 1 : 2)} ms';
    return '<span class="num">${Html.esc(text)}</span>';
  }

  static String _mono(Object? v, {bool cut = true, bool wide = false}) =>
      '<span class="path${cut ? ' cut' : ''}${wide ? ' wide' : ''}" '
      'title="${Html.esc(v)}">${Html.esc(v)}</span>';

  static String _oneLine(Object? v) =>
      _s(v).replaceAll(RegExp(r'\s+'), ' ').trim();

  String _go(StoredEntry e, String html) =>
      '<a class="go" href="${Html.esc(link(e))}">$html</a>';

  /// a tag as a link: `key:value` to that search, any other tag to
  /// the exact tag filter
  String chipLink(EntryType type, String tag) {
    int colon = tag.indexOf(':');
    SearchQuery q = SearchQuery.parse(tag);
    bool field =
        colon > 0 &&
        q.terms.length == 1 &&
        q.terms.single.key == tag.substring(0, colon) &&
        '${q.terms.single.key}:${q.terms.single.value}' == tag;
    String href = field
        ? listUrl(
            type,
            search: SearchQuery.field(
              q.terms.single.key!,
              q.terms.single.value,
            ),
          )
        : listUrl(type, tag: tag);
    return '<a class="chip" href="${Html.esc(href)}" '
        'title="${Html.esc(tag)}">${Html.esc(tag)}</a>';
  }

  /// [html] as a link to the search `key:value` of [type]
  String searchLink(EntryType type, String key, Object? value, String html) =>
      value == null || '$value'.isEmpty
      ? html
      : '<a class="find" href="${Html.esc(listUrl(type, search: SearchQuery.field(key, value)))}" '
            'title="${Html.esc('Search ${SearchQuery.field(key, value)}')}">$html</a>';

  /// examples for the search help of [type]
  static List<String> searchExamples(EntryType type) => switch (type) {
    EntryType.request => <String>[
      'method:post status:500',
      'path:/orders -status:200',
      'status:4*',
    ],
    EntryType.httpClient => <String>['method:get url:api.', 'status:5*'],
    EntryType.query => <String>['sql:users', 'connection:mysql slow:true'],
    EntryType.exception => <String>['class:StateError', 'message:"not found"'],
    EntryType.job => <String>['name:SendMail status:failed', 'queue:emails'],
    EntryType.cache => <String>['action:missed key:user'],
    EntryType.mail => <String>['subject:welcome', 'to:@example.com'],
    EntryType.log => <String>['level:error', 'message:timeout'],
    EntryType.model => <String>['model:User action:deleted'],
    EntryType.redis => <String>['command:get'],
    _ => <String>['name:x', '-word'],
  };

  // ---- the shell ----

  static const List<(String, List<EntryType>)> groups =
      <(String, List<EntryType>)>[
        ('HTTP', <EntryType>[EntryType.request, EntryType.httpClient]),
        (
          'Data',
          <EntryType>[
            EntryType.query,
            EntryType.model,
            EntryType.cache,
            EntryType.redis,
          ],
        ),
        (
          'Background',
          <EntryType>[EntryType.job, EntryType.batch, EntryType.schedule],
        ),
        (
          'App',
          <EntryType>[
            EntryType.exception,
            EntryType.log,
            EntryType.dump,
            EntryType.event,
            EntryType.gate,
            EntryType.mail,
            EntryType.notification,
            EntryType.view,
          ],
        ),
      ];

  /// the left rail: the brand, the types with a watcher, monitoring
  String rail(String current) {
    StringBuffer out = StringBuffer(
      '<a class="brand" href="${Html.esc('$base/requests')}">${Icons.logo}'
      '<span>Telescope<small>Dox</small></span></a><div class="navs">',
    );
    for (var (String name, List<EntryType> types) in groups) {
      List<EntryType> on = types.where(Telescope.watches).toList();
      if (on.isEmpty) continue;
      out.write('<nav class="navgroup"><h4>${Html.esc(name)}</h4>');
      for (EntryType t in on) {
        int n = counts[t.slug] ?? 0;
        String cls =
            'nav${t.slug == current ? ' on' : ''}${n == 0 ? ' zero' : ''}';
        out.write(
          '<a class="$cls" href="${Html.esc('$base/${t.slug}')}"'
          '${t.slug == current ? ' aria-current="page"' : ''}>'
          '${Icons.of(t)}<span>${Html.esc(t.title)}</span>'
          '<span class="n">${n == 0 ? '' : Html.esc(_count(n))}</span></a>',
        );
      }
      out.write('</nav>');
    }
    out.write(
      '<nav class="navgroup"><h4>Setup</h4>'
      '<a class="nav${current == 'monitoring' ? ' on' : ''}" '
      'href="${Html.esc('$base/monitoring')}">${Icons.monitor}'
      '<span>Monitored tags</span></a></nav></div>',
    );
    out.write('<div class="railfoot"><nav class="theme" aria-label="Theme">');
    for (var (String value, String label, String icon)
        in <(String, String, String)>[
          ('system', 'System', Icons.system),
          ('light', 'Light', Icons.sun),
          ('dark', 'Dark', Icons.moon),
        ]) {
      bool on = (theme.isEmpty ? 'system' : theme) == value;
      String href =
          '$base/theme/$value?back=${Uri.encodeQueryComponent(here.isEmpty ? '$base/requests' : here)}';
      out.write(
        '<a href="${Html.esc(href)}" title="${Html.esc('$label theme')}"'
        '${on ? ' aria-current="true"' : ''}>$icon<span>$label</span></a>',
      );
    }
    out.write('</nav></div>');
    return out.toString();
  }

  static String _count(int n) =>
      n >= 10000 ? '${(n / 1000).floor()}k' : n.toString();

  /// the address of the list of [type] with these filters; empty ones
  /// are left out
  String listUrl(
    EntryType type, {
    String tag = '',
    String search = '',
    bool live = false,
    int page = 1,
  }) {
    List<String> q = <String>[
      if (search.isNotEmpty) 'q=${Uri.encodeQueryComponent(search)}',
      if (tag.isNotEmpty) 'tag=${Uri.encodeQueryComponent(tag)}',
      if (page > 1) 'page=$page',
      if (live) 'live=1',
    ];
    return '$base/${type.slug}${q.isEmpty ? '' : '?${q.join('&')}'}';
  }

  /// what the search box of [type] looks in, for its placeholder
  static String searchHint(EntryType type) => switch (type) {
    EntryType.request => 'path, method, status, tag',
    EntryType.httpClient => 'URL, method, status',
    EntryType.query => 'SQL, table, connection',
    EntryType.exception => 'class, message, file',
    EntryType.job => 'job name, queue, status',
    EntryType.batch => 'name, status',
    EntryType.schedule => 'task, cron, outcome',
    EntryType.cache => 'key, action',
    EntryType.redis => 'command',
    EntryType.model => 'model, action, id',
    EntryType.log => 'message, level',
    EntryType.mail => 'subject, address',
    EntryType.notification => 'class, channel',
    EntryType.gate => 'ability, result',
    EntryType.view => 'view name',
    _ => 'any text, tag',
  };

  /// The top bar: the title, then the tools. [type] gets the search box
  /// and the Live switch.
  String top(
    String titleHtml, {
    EntryType? type,
    String tag = '',
    String search = '',
    String back = '',
  }) {
    StringBuffer out = StringBuffer('<h1>$titleHtml</h1><div class="tools">');
    if (type != null) {
      String label = 'Search ${type.title.toLowerCase()}';
      out.write(
        '<form class="search" method="get" action="${Html.esc('$base/${type.slug}')}" role="search">'
        '${Icons.search}<input type="search" name="q" value="${Html.esc(search)}" '
        'maxlength="${SearchQuery.maxLength}" '
        'placeholder="${Html.esc('$label: ${searchHint(type)}…')}" aria-label="${Html.esc(label)}">'
        '${tag.isEmpty ? '' : '<input type="hidden" name="tag" value="${Html.esc(tag)}">'}'
        '${live ? '<input type="hidden" name="live" value="1">' : ''}'
        '${search.isEmpty ? '' : '<a class="x" href="${Html.esc(listUrl(type, tag: tag, live: live))}" title="Clear the search" aria-label="Clear the search">×</a>'}'
        '</form>'
        '<details class="confirm help"><summary class="btn" title="Search help">?</summary>'
        '<div class="pop"><p>Words and <code>key:value</code> terms. Every term must match.</p>'
        '<ul>'
        '<li><code>boom</code> finds the text anywhere, also in tags</li>'
        '<li><code>status:500</code> a field or a tag; <code>status:5*</code> its start</li>'
        '<li><code>-status:200</code> leaves out; <code>"two words"</code> is one term</li>'
        '</ul><p>Examples: ${searchExamples(type).map((String x) => '<a href="${Html.esc(listUrl(type, search: x, live: live))}"><code>${Html.esc(x)}</code></a>').join(' ')}</p>'
        '</div></details>',
      );
      String liveHref = listUrl(type, tag: tag, search: search, live: !live);
      out.write(
        '<a class="btn live${live ? ' on' : ''}" href="${Html.esc(liveHref)}" '
        'title="${live ? 'Stop the refresh' : 'Refresh this list every 5 seconds'}">'
        '<span class="dot"></span>${live ? 'Live' : 'Go live'}</a>',
      );
    }
    String backTo = back.isEmpty ? '$base/${type?.slug ?? 'requests'}' : back;
    out.write(
      '<form method="post" action="${Html.esc('$base/pause')}">'
      '<input type="hidden" name="paused" value="${paused ? 0 : 1}">'
      '<input type="hidden" name="back" value="${Html.esc(backTo)}">'
      '<button class="btn${paused ? ' primary' : ''}">'
      '${paused ? '${Icons.play}Resume recording' : '${Icons.pause}Pause recording'}'
      '</button></form>'
      '<details class="confirm"><summary class="btn danger">${Icons.trash}Clear</summary>'
      '<div class="pop"><p>Remove every entry of every type? This can not be undone.</p>'
      '<form method="post" action="${Html.esc('$base/clear')}">'
      '<button class="btn danger solid">Remove all entries</button></form></div></details>',
    );
    out.write('</div>');
    return out.toString();
  }

  /// the bar that says the recording is paused
  String get banner => paused
      ? '<div class="paused" role="status">${Icons.pause}Recording paused'
            '<span>No new entries are stored, in every isolate and process.</span></div>'
      : '';

  /// a whole page
  String page({
    required String title,
    required String current,
    required String top,
    required String body,
    int refresh = 0,
  }) => Html.page(
    title: title,
    rail: rail(current),
    top: top,
    banner: banner,
    body: body,
    refresh: refresh,
    theme: theme,
  );

  // ---- lists ----

  /// the columns and the row class of [type]
  (List<Column>, String Function(StoredEntry)) columns(
    EntryType type,
    Map<String, int> families,
  ) {
    String c(StoredEntry e, String key) => _s(e.content[key]);
    Column time = Column(
      'When',
      (StoredEntry e) => when(e.createdAt),
      cls: 'when fit r',
    );
    String none(StoredEntry e) => '';
    return switch (type) {
      EntryType.request => (
        <Column>[
          Column(
            'Method',
            (StoredEntry e) => Html.method(e.content['method']),
            cls: 'fit',
          ),
          Column(
            'Path',
            (StoredEntry e) => _go(e, _mono(e.content['uri'], wide: true)),
          ),
          Column(
            'Status',
            (StoredEntry e) => Html.status(e.content['status']),
            cls: 'fit',
          ),
          Column(
            'Duration',
            (StoredEntry e) => ms(e.content['duration']),
            cls: 'fit r',
          ),
          time,
        ],
        (StoredEntry e) => _statusRow(e.content['status']),
      ),
      EntryType.httpClient => (
        <Column>[
          Column(
            'Method',
            (StoredEntry e) => Html.method(e.content['method']),
            cls: 'fit',
          ),
          Column(
            'URL',
            (StoredEntry e) => _go(e, _mono(e.content['url'], wide: true)),
          ),
          Column(
            'Status',
            (StoredEntry e) => Html.status(e.content['status'] ?? 'failed'),
            cls: 'fit',
          ),
          Column(
            'Duration',
            (StoredEntry e) => ms(e.content['duration']),
            cls: 'fit r',
          ),
          time,
        ],
        (StoredEntry e) => e.content['status'] == null
            ? 'err'
            : _statusRow(e.content['status']),
      ),
      EntryType.query => (
        <Column>[
          Column(
            'Query',
            (StoredEntry e) =>
                _go(e, _mono(_oneLine(e.content['sql']), wide: true)),
          ),
          Column(
            '',
            (StoredEntry e) =>
                e.content['slow'] == true ? Html.pill('slow', 'err') : '',
            cls: 'fit',
          ),
          Column(
            'Connection',
            (StoredEntry e) =>
                '<span class="dim">${Html.esc(c(e, 'connection'))}</span>',
            cls: 'fit hide-sm',
          ),
          Column(
            'Time',
            (StoredEntry e) => ms(e.content['time']),
            cls: 'fit r',
          ),
          time,
        ],
        (StoredEntry e) => e.content['slow'] == true ? 'warn' : '',
      ),
      EntryType.exception => (
        <Column>[
          Column(
            'Exception',
            (StoredEntry e) =>
                _go(e, '<strong>${Html.esc(c(e, 'class'))}</strong>'),
            cls: 'fit',
          ),
          Column(
            'Message',
            (StoredEntry e) =>
                '<span class="cut wide" title="${Html.esc(c(e, 'message'))}">${Html.esc(_oneLine(e.content['message']))}</span>',
          ),
          Column(
            'Occurrences',
            (StoredEntry e) =>
                '<span class="num">${Html.esc(_times(families[e.familyHash] ?? 1))}</span>',
            cls: 'fit r',
          ),
          time,
        ],
        (StoredEntry e) => 'err',
      ),
      EntryType.job => (
        <Column>[
          Column(
            'Job',
            (StoredEntry e) =>
                _go(e, '<strong>${Html.esc(c(e, 'name'))}</strong>'),
          ),
          Column(
            'Queue',
            (StoredEntry e) =>
                '<span class="dim">${Html.esc(c(e, 'queue'))}</span>',
            cls: 'fit hide-sm',
          ),
          Column(
            'Status',
            (StoredEntry e) => _jobStatus(e.content['status']),
            cls: 'fit',
          ),
          Column(
            'Tries',
            (StoredEntry e) =>
                '<span class="num">${Html.esc(c(e, 'attempts'))}${e.content['tries'] == null ? '' : ' / ${Html.esc(c(e, 'tries'))}'}</span>',
            cls: 'fit r',
          ),
          Column(
            'Duration',
            (StoredEntry e) => ms(e.content['duration']),
            cls: 'fit r',
          ),
          time,
        ],
        (StoredEntry e) => e.content['status'] == 'failed' ? 'err' : '',
      ),
      EntryType.batch => (
        <Column>[
          Column(
            'Batch',
            (StoredEntry e) => _go(
              e,
              '<strong>${Html.esc(c(e, 'name').isEmpty ? c(e, 'batch_id') : c(e, 'name'))}</strong>',
            ),
          ),
          Column(
            'Status',
            (StoredEntry e) => _jobStatus(e.content['status']),
            cls: 'fit',
          ),
          Column(
            'Jobs',
            (StoredEntry e) =>
                '<span class="num">${Html.esc(c(e, 'total_jobs'))}</span>',
            cls: 'fit r',
          ),
          Column(
            'Failed',
            (StoredEntry e) =>
                '<span class="num">${Html.esc(c(e, 'failed_jobs'))}</span>',
            cls: 'fit r',
          ),
          time,
        ],
        (StoredEntry e) => e.content['status'] == 'failed' ? 'err' : '',
      ),
      EntryType.schedule => (
        <Column>[
          Column(
            'Task',
            (StoredEntry e) =>
                _go(e, '<strong>${Html.esc(c(e, 'name'))}</strong>'),
          ),
          Column(
            'Cron',
            (StoredEntry e) => '<code>${Html.esc(c(e, 'expression'))}</code>',
            cls: 'fit hide-sm',
          ),
          Column(
            'Outcome',
            (StoredEntry e) => _jobStatus(e.content['outcome']),
            cls: 'fit',
          ),
          Column(
            'Duration',
            (StoredEntry e) => ms(e.content['duration']),
            cls: 'fit r',
          ),
          time,
        ],
        (StoredEntry e) => e.content['outcome'] == 'failed' ? 'err' : '',
      ),
      EntryType.cache => (
        <Column>[
          Column(
            'Action',
            (StoredEntry e) => _cacheAction(e.content['type']),
            cls: 'fit',
          ),
          Column(
            'Key',
            (StoredEntry e) => _go(e, _mono(e.content['key'], wide: true)),
          ),
          Column(
            'TTL',
            (StoredEntry e) => e.content['expiration'] == null
                ? ''
                : '<span class="num dim">${Html.esc(c(e, 'expiration'))}s</span>',
            cls: 'fit r hide-sm',
          ),
          time,
        ],
        none,
      ),
      EntryType.redis => (
        <Column>[
          Column(
            'Command',
            (StoredEntry e) => _go(e, _mono(e.content['command'], wide: true)),
          ),
          Column(
            'Time',
            (StoredEntry e) => ms(e.content['time']),
            cls: 'fit r',
          ),
          time,
        ],
        none,
      ),
      EntryType.model => (
        <Column>[
          Column(
            'Model',
            (StoredEntry e) => _go(
              e,
              '<strong>${Html.esc(c(e, 'model'))}</strong><span class="dim"> #${Html.esc(c(e, 'key'))}</span>',
            ),
          ),
          Column(
            'Action',
            (StoredEntry e) => _modelAction(e.content['action']),
            cls: 'fit',
          ),
          time,
        ],
        none,
      ),
      EntryType.log => (
        <Column>[
          Column(
            'Level',
            (StoredEntry e) => _level(e.content['level']),
            cls: 'fit',
          ),
          Column(
            'Message',
            (StoredEntry e) => _go(
              e,
              '<span class="cut wide" title="${Html.esc(c(e, 'message'))}">${Html.esc(_oneLine(e.content['message']))}</span>',
            ),
          ),
          Column(
            'Source',
            (StoredEntry e) =>
                '<span class="dim">${Html.esc(c(e, 'source'))}</span>',
            cls: 'fit hide-sm',
          ),
          time,
        ],
        (StoredEntry e) => _levelRow(e.content['level']),
      ),
      EntryType.mail => (
        <Column>[
          Column(
            'Subject',
            (StoredEntry e) =>
                _go(e, '<strong>${Html.esc(c(e, 'subject'))}</strong>'),
          ),
          Column(
            'To',
            (StoredEntry e) =>
                '<span class="cut dim" title="${Html.esc(c(e, 'to'))}">${Html.esc(c(e, 'to'))}</span>',
          ),
          time,
        ],
        none,
      ),
      EntryType.gate => (
        <Column>[
          Column(
            'Ability',
            (StoredEntry e) => _go(e, _mono(e.content['ability'])),
          ),
          Column(
            'Result',
            (StoredEntry e) => Html.pill(
              c(e, 'result'),
              c(e, 'result') == 'allowed' ? 'ok' : 'warn',
            ),
            cls: 'fit',
          ),
          Column(
            'User',
            (StoredEntry e) =>
                '<span class="dim num">${Html.esc(c(e, 'user'))}</span>',
            cls: 'fit',
          ),
          time,
        ],
        none,
      ),
      EntryType.notification => (
        <Column>[
          Column(
            'Notification',
            (StoredEntry e) =>
                _go(e, '<strong>${Html.esc(c(e, 'notification'))}</strong>'),
          ),
          Column(
            'Channel',
            (StoredEntry e) =>
                '<span class="dim">${Html.esc(c(e, 'channel'))}</span>',
            cls: 'fit',
          ),
          Column(
            'To',
            (StoredEntry e) =>
                '<span class="dim">${Html.esc(c(e, 'notifiable'))}</span>',
            cls: 'fit hide-sm',
          ),
          time,
        ],
        (StoredEntry e) => e.content['error'] == null ? '' : 'err',
      ),
      EntryType.view => (
        <Column>[
          Column('View', (StoredEntry e) => _go(e, _mono(e.content['name']))),
          Column(
            'Data',
            (StoredEntry e) =>
                '<span class="cut dim">${Html.esc((e.content['data'] is List ? (e.content['data'] as List<Object?>).join(', ') : ''))}</span>',
          ),
          time,
        ],
        none,
      ),
      _ => (
        <Column>[
          Column(
            'Entry',
            (StoredEntry e) => _go(
              e,
              '<span class="cut wide">${Html.esc(_oneLine(_summary(e)))}</span>',
            ),
          ),
          time,
        ],
        none,
      ),
    };
  }

  static String _times(int n) => n == 1 ? '1 time' : '$n times';

  static String _statusRow(Object? status) {
    int code = int.tryParse(_s(status)) ?? 0;
    return code >= 500
        ? 'err'
        : code >= 400
        ? 'warn'
        : '';
  }

  static String _jobStatus(Object? status) {
    String s = _s(status);
    String kind = switch (s) {
      'failed' => 'err',
      'processed' || 'ran' || 'finished' => 'ok',
      'pending' || 'dispatched' => 'info',
      _ => 'warn',
    };
    return Html.pill(s, kind);
  }

  static String _cacheAction(Object? action) {
    String a = _s(action);
    return Html.pill(a, switch (a) {
      'hit' => 'ok',
      'missed' => 'warn',
      'set' => 'info',
      'forget' || 'flush' => 'err',
      _ => '',
    });
  }

  static String _modelAction(Object? action) {
    String a = _s(action);
    return Html.pill(a, switch (a) {
      'created' => 'ok',
      'updated' || 'restored' => 'info',
      _ => 'err',
    });
  }

  static String _level(Object? level) {
    String l = _s(level);
    return Html.pill(l, switch (l) {
      'error' || 'danger' => 'err',
      'warn' || 'warning' => 'warn',
      'success' => 'ok',
      'info' => 'info',
      _ => '',
    });
  }

  static String _levelRow(Object? level) => switch (_s(level)) {
    'error' || 'danger' => 'err',
    'warn' || 'warning' => 'warn',
    _ => '',
  };

  /// a line for a type with no own columns
  static String _summary(StoredEntry e) {
    for (String key in <String>[
      'summary',
      'name',
      'key',
      'subject',
      'ability',
      'url',
      'model',
      'dump',
    ]) {
      Object? v = e.content[key];
      if (v != null) return v is String ? v : Html.jsonText(v);
    }
    return Html.jsonText(e.content);
  }

  /// a table of [entries]
  String table(
    List<StoredEntry> entries,
    List<Column> cols,
    String Function(StoredEntry) rowClass,
  ) {
    StringBuffer out = StringBuffer(
      '<div class="scroll"><table class="t"><thead><tr>',
    );
    for (Column col in cols) {
      out.write('<th class="${col.cls}">${Html.esc(col.head)}</th>');
    }
    out.write('</tr></thead><tbody>');
    for (StoredEntry e in entries) {
      out.write('<tr class="${rowClass(e)}">');
      for (Column col in cols) {
        out.write('<td class="${col.cls}">${col.cell(e)}</td>');
      }
      out.write('</tr>');
    }
    out.write('</tbody></table></div>');
    return out.toString();
  }

  static String emptyText(EntryType type) => switch (type) {
    EntryType.request =>
      'Requests that match a route show here. Open a page of the app.',
    EntryType.query => 'The queries of requests, jobs and tasks show here.',
    EntryType.exception => 'Errors that Dox reports (5xx) show here.',
    EntryType.job =>
      'Jobs show here when they are pushed and when a worker runs them.',
    EntryType.mail => 'Emails that dox_mailer sends show here.',
    EntryType.cache => 'Cache calls (get, put, forget) show here.',
    EntryType.event => 'Your own entries show here: Telescope.record(...) with a TelescopeEntry of the type event.',
    EntryType.dump => 'Values that you give to Telescope.dump(...) show here.',
    EntryType.schedule =>
      'Scheduled tasks show here each time the scheduler runs one.',
    _ => 'Entries of this type show here when the app makes them.',
  };

  /// the list page body of [type]. [total] is the number of matches
  /// when a filter is on.
  String list(
    EntryType type,
    List<StoredEntry> entries, {
    required String tag,
    String search = '',
    int? total,
    bool failed = false,
    required int page,
    required bool hasMore,
    required Map<String, int> families,
  }) {
    var (List<Column> cols, String Function(StoredEntry) rowClass) = columns(
      type,
      families,
    );
    String name = type.title.toLowerCase();
    bool filtered = tag.isNotEmpty || search.isNotEmpty;
    StringBuffer out = StringBuffer();
    if (filtered) {
      int n = total ?? entries.length;
      out.write(
        '<div class="found"><span class="num"><strong>${Html.esc(n)}</strong> '
        '${Html.esc(n == 1 ? 'match' : 'matches')}</span>'
        '${search.isEmpty ? '' : '<span>for <q>${Html.esc(search)}</q></span>'}',
      );
      if (tag.isNotEmpty) {
        out.write(
          '<span class="chip">tag ${Html.esc(tag)}'
          '<a href="${Html.esc(listUrl(type, search: search, live: live))}" '
          'title="Remove the tag filter" aria-label="Remove the tag filter">×</a></span>',
        );
      }
      out.write(
        '<a class="clear" href="${Html.esc(listUrl(type, live: live))}">Clear all filters</a></div>',
      );
    }
    out.write('<section class="card">');
    if (failed) {
      out.write(
        filtered
            ? '<div class="empty"><strong>The search failed</strong>'
                  'The database could not run it. Try other terms.</div>'
            : '<div class="empty"><strong>The list could not be loaded</strong>'
                  'The database gave an error. The log of the app has it.</div>',
      );
    } else if (entries.isEmpty) {
      String what = <String>[
        if (search.isNotEmpty) '“$search”',
        if (tag.isNotEmpty) 'the tag $tag',
      ].join(' and ');
      out.write(
        filtered
            ? '<div class="empty"><strong>No ${Html.esc(name)} match ${Html.esc(what)}</strong>'
                  'Try fewer terms. Every term must match the entry or one of its tags.</div>'
            : '<div class="empty"><strong>No ${Html.esc(name)} yet</strong>'
                  '${Html.esc(emptyText(type))}</div>',
      );
    } else {
      out.write(table(entries, cols, rowClass));
    }
    out.write('</section>');
    if (page > 1 || hasMore) {
      String prev = page > 1
          ? listUrl(type, tag: tag, search: search, live: live, page: page - 1)
          : '#';
      String next = hasMore
          ? listUrl(type, tag: tag, search: search, live: live, page: page + 1)
          : '#';
      out.write(
        '<nav class="pager" aria-label="Pages">'
        '<a class="btn" href="${Html.esc(prev)}" aria-disabled="${page <= 1}">${Icons.back}Newer</a>'
        '<span class="num">Page ${Html.esc(page)}</span>'
        '<a class="btn" href="${Html.esc(next)}" aria-disabled="${!hasMore}">Older${Icons.next}</a>'
        '</nav>',
      );
    }
    return out.toString();
  }

  // ---- details ----

  /// the detail page body of [entry]
  String detail(
    StoredEntry entry,
    List<StoredEntry> batch,
    List<String> tags,
    int occurrences, {
    int? batchTotal,
  }) {
    EntryType type = entry.type ?? EntryType.event;
    Map<String, Object?> c = entry.content;
    _tags = <String>[for (String t in tags) chipLink(type, t)];
    StringBuffer out = StringBuffer();
    String main = switch (type) {
      EntryType.request => _request(entry, c),
      EntryType.query => _query(entry, c, batch),
      EntryType.exception => _exception(entry, c, occurrences),
      EntryType.job => _job(entry, c),
      EntryType.mail => _mail(entry, c),
      EntryType.log => _log(entry, c),
      _ => _generic(entry, c),
    };
    TimelineItem? root = TimelineLayout.rootOf(<TimelineItem>[
      for (StoredEntry e in batch) TimelineItem.of(e),
    ]);
    _rootUuid = root?.entry.uuid;
    if (root != null && root.entry.uuid == entry.uuid) {
      // the timeline comes right after the head card
      int head = main.indexOf('</section>') + '</section>'.length;
      main =
          '${main.substring(0, head)}${TraceExplorer(base, filter: traceFilter, rootTags: tags, from: from, batchTotal: batchTotal).render(batch)}'
          '${main.substring(head)}';
    }
    out.write(main);
    out.write(_related(entry, batch));
    return out.toString();
  }

  /// the tag chips of the entry on the detail page
  List<String> _tags = const <String>[];

  /// the facts every entry has
  List<(String, String)> _common(StoredEntry e) => <(String, String)>[
    (
      'Happened',
      '${when(e.createdAt)}<br><span class="dim num">${Html.esc(e.createdAt == null ? '' : _abs(e.createdAt!))}</span>',
    ),
    (
      'Batch',
      '<code title="${Html.esc(e.batchId)}">${Html.esc(e.batchId.length > 12 ? '${e.batchId.substring(0, 12)}…' : e.batchId)}</code>',
    ),
    ('Tags', _tags.isEmpty ? '' : '<div class="chips">${_tags.join()}</div>'),
  ];

  static String _fact(Object? v) =>
      v == null || '$v'.isEmpty ? '' : Html.esc(v);

  String _head(String lead, List<(String, String)> facts, {String msg = ''}) =>
      '<section class="card head"><div class="lead">$lead</div>'
      '${msg.isEmpty ? '' : '<div class="msg">$msg</div>'}'
      '${Html.facts(facts)}</section>';

  static String _code(Object? v) =>
      v is Map || v is List ? JsonView.render(v) : _text(v);

  static String _text(Object? v) {
    if (v == null || '$v'.isEmpty) return '<p class="note">Empty.</p>';
    if (v == '********') return '<p><span class="j-h">********</span></p>';
    return '<pre class="code">${Html.esc(v)}</pre>';
  }

  static Map<Object?, Object?> _map(Object? v) =>
      v is Map ? v : const <Object?, Object?>{};

  String _request(StoredEntry e, Map<String, Object?> c) {
    String head = _head(
      '${searchLink(EntryType.request, 'method', c['method'], Html.method(c['method']))}'
      '<span class="path">${Html.esc(c['uri'])}</span>'
      '${searchLink(EntryType.request, 'status', c['status'], Html.status(c['status']))}',
      <(String, String)>[
        ('Duration', ms(c['duration'])),
        (
          'Route',
          c['route'] == null
              ? ''
              : searchLink(
                  EntryType.request,
                  'route',
                  c['route'],
                  '<code>${Html.esc(c['route'])}</code>',
                ),
        ),
        ('Client IP', _fact(c['ip'])),
        ('User', _fact(c['user'])),
        (
          'Process memory',
          c['memory'] == null
              ? ''
              : '<span class="num" title="The memory of the whole app process when the request ended, not of this request">'
                    '${Html.esc(c['memory'])} MB</span>',
        ),
        (
          'Isolate',
          c['isolate'] == null
              ? ''
              : '<span class="num">${Html.esc(c['isolate'])}</span>${c['isolate_group'] == true ? ' <span class="dim">(own group)</span>' : ''}',
        ),
        ..._common(e),
      ],
    );
    String tabs = Html.tabs('req', <(String, int?, String)>[
      ('Payload', null, _code(c['payload'])),
      (
        'Headers',
        _map(c['headers']).length,
        Html.keyValues(_map(c['headers'])),
      ),
      ('Session', null, _code(c['session'])),
      ('Response', null, _code(c['response'])),
      (
        'Response headers',
        _map(c['response_headers']).length,
        Html.keyValues(_map(c['response_headers'])),
      ),
    ]);
    return '$head<section class="card">$tabs</section>';
  }

  String _query(
    StoredEntry e,
    Map<String, Object?> c,
    List<StoredEntry> batch,
  ) {
    int same = batch
        .where(
          (StoredEntry o) =>
              o.familyHash != null && o.familyHash == e.familyHash,
        )
        .length;
    String marks =
        '${c['slow'] == true ? Html.pill('slow', 'err') : ''}'
        '${same > 1 ? Html.pill('duplicate: ran $same times in this batch', 'warn') : ''}';
    Map<Object?, Object?> bindings = _map(c['bindings']);
    return '<section class="card head">'
        '${marks.isEmpty ? '' : '<div class="lead">$marks</div>'}'
        '${SqlView.render(_s(c['sql']))}'
        '${Html.facts(<(String, String)>[('Time', ms(c['time'])), ('Connection', _fact(c['connection'])), ..._common(e)])}'
        '</section>'
        '<section class="card sect"><h2>Bindings<span class="n">${bindings.length}</span></h2>'
        '${Html.keyValues(bindings)}</section>';
  }

  String _exception(StoredEntry e, Map<String, Object?> c, int occurrences) {
    String head = _head(
      '${Html.pill('error', 'err')}<span class="path">${Html.esc(c['class'])}</span>',
      <(String, String)>[
        (
          'Occurrences',
          '<span class="num">${Html.esc(_times(occurrences < 1 ? 1 : occurrences))}</span>',
        ),
        ..._common(e),
      ],
      msg:
          '${Html.esc(c['message'])}'
          '${c['place'] == null ? '' : '<span class="where">at ${Html.esc(c['place'])}</span>'}',
    );
    return '$head<section class="card sect"><h2>Stack trace</h2>'
        '${TraceView.render(_s(c['trace']))}</section>';
  }

  String _job(StoredEntry e, Map<String, Object?> c) {
    String head = _head(
      '<span>${Html.esc(c['name'])}</span>${_jobStatus(c['status'])}',
      <(String, String)>[
        ('Queue', _fact(c['queue'])),
        ('Connection', _fact(c['connection'])),
        (
          'Try',
          c['attempts'] == null
              ? ''
              : '<span class="num">${Html.esc(c['attempts'])}${c['tries'] == null ? '' : ' of ${Html.esc(c['tries'])}'}</span>',
        ),
        ('Duration', ms(c['duration'])),
        (
          'Delay',
          c['delay'] == null
              ? ''
              : '<span class="num">${Html.esc(c['delay'])} s</span>',
        ),
        (
          'Job id',
          c['job_id'] == null ? '' : '<code>${Html.esc(c['job_id'])}</code>',
        ),
        ..._common(e),
      ],
    );
    String error = c['error'] == null
        ? ''
        : '<section class="card sect"><h2>Error</h2>${_text(c['error'])}</section>';
    return '$head$error<section class="card sect"><h2>Data</h2>${_code(c['data'])}</section>';
  }

  String _mail(StoredEntry e, Map<String, Object?> c) {
    String head = _head(
      '<span>${Html.esc(c['subject'])}</span>',
      <(String, String)>[
        ('From', _fact(c['from'])),
        ('To', _fact(c['to'])),
        ('Cc', _fact(c['cc'])),
        ('Bcc', _fact(c['bcc'])),
        (
          'Message id',
          c['message_id'] == null
              ? ''
              : '<code>${Html.esc(c['message_id'])}</code>',
        ),
        ..._common(e),
      ],
    );
    Object? html = c['html'];
    List<(String, int?, String)> tabs = <(String, int?, String)>[
      if (html is String)
        (
          'Preview',
          null,
          // the mail runs in a sandbox with no script and no same origin:
          // its HTML can not reach the dashboard
          '<iframe sandbox="" class="mail" referrerpolicy="no-referrer" '
              'title="Preview of the email" srcdoc="${Html.esc(html)}"></iframe>',
        ),
      if (html is String)
        ('HTML source', null, '<div class="panel-pad">${_text(html)}</div>'),
      ('Text', null, '<div class="panel-pad">${_text(c['text'])}</div>'),
    ];
    return '$head<section class="card">${Html.tabs('mail', tabs, flush: true)}</section>';
  }

  String _log(StoredEntry e, Map<String, Object?> c) {
    String head = _head(
      '${_level(c['level'])}<span class="dim">${Html.esc(c['source'])}</span>',
      _common(e),
      msg: Html.esc(c['message']),
    );
    return '$head<section class="card sect"><h2>Context</h2>${_code(c['context'])}</section>';
  }

  String _generic(StoredEntry e, Map<String, Object?> c) {
    List<(String, String)> facts = <(String, String)>[];
    List<String> blocks = <String>[];
    for (MapEntry<String, Object?> f in c.entries) {
      Object? v = f.value;
      if (f.key == 'summary') continue;
      bool big =
          v is Map ||
          v is List ||
          (v is String && (v.length > 80 || v.contains('\n')));
      if (big) {
        blocks.add(
          '<section class="card sect"><h2>${Html.esc(_label(f.key))}</h2>${_code(v)}</section>',
        );
      } else if (v != null) {
        facts.add((_label(f.key), Html.esc(v)));
      }
    }
    String lead = '<span>${Html.esc(_oneLine(_summary(e)))}</span>';
    return '${_head(lead, <(String, String)>[...facts, ..._common(e)])}${blocks.join()}';
  }

  static String _label(String key) {
    String s = key.replaceAll('_', ' ');
    return s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
  }

  /// the other entries of the same request, job or task, in tabs
  /// a link to the timeline on the page of the root, from another entry
  String _timelineLink(List<StoredEntry> batch, StoredEntry entry) {
    String? root = _rootUuid;
    if (root == null || root == entry.uuid) return '';
    StoredEntry r = batch.firstWhere((StoredEntry e) => e.uuid == root);
    return ' <a href="${Html.esc('$base/${r.type?.slug}/$root$_fromQuery#timeline')}">See the trace</a>';
  }

  /// the root entry of the batch on the detail page, for its timeline
  String? _rootUuid;

  String _related(StoredEntry entry, List<StoredEntry> batch) {
    List<StoredEntry> others = <StoredEntry>[
      for (StoredEntry e in batch)
        if (e.uuid != entry.uuid) e,
    ];
    if (others.isEmpty) return '';
    Map<String, int> sqlCount = <String, int>{};
    for (StoredEntry e in others) {
      if (e.type == EntryType.query && e.familyHash != null) {
        sqlCount[e.familyHash!] = (sqlCount[e.familyHash!] ?? 0) + 1;
      }
    }
    List<(String, int?, String)> tabs = <(String, int?, String)>[];
    for (EntryType type in _relatedOrder) {
      List<StoredEntry> of = <StoredEntry>[
        for (StoredEntry e in others)
          if (e.type == type) e,
      ];
      if (of.isEmpty) continue;
      var (List<Column> cols, String Function(StoredEntry) rowClass) = columns(
        type,
        const <String, int>{},
      );
      if (type == EntryType.query) {
        cols = <Column>[
          cols.first,
          Column('', (StoredEntry e) {
            String marks = e.content['slow'] == true
                ? Html.pill('slow', 'err')
                : '';
            if ((sqlCount[e.familyHash] ?? 0) > 1) {
              marks += Html.pill('duplicate', 'warn');
            }
            return marks;
          }, cls: 'fit'),
          ...cols.skip(2),
        ];
      }
      tabs.add((type.title, of.length, table(of, cols, rowClass)));
    }
    return '<section class="card"><div class="sect" style="padding-bottom:0"><h2>Same batch'
        '<span class="n">${others.length}</span></h2>'
        '<p class="note" style="margin:0">What the same request, job or task did.'
        '${_timelineLink(batch, entry)}</p></div>'
        '${Html.tabs('rel', tabs, flush: true)}</section>';
  }

  static const List<EntryType> _relatedOrder = <EntryType>[
    EntryType.request,
    EntryType.query,
    EntryType.exception,
    EntryType.log,
    EntryType.model,
    EntryType.cache,
    EntryType.redis,
    EntryType.job,
    EntryType.mail,
    EntryType.notification,
    EntryType.gate,
    EntryType.httpClient,
    EntryType.view,
    EntryType.event,
    EntryType.dump,
    EntryType.schedule,
    EntryType.batch,
  ];

  // ---- monitoring ----

  String monitoring(Set<String> tags) {
    String action = Html.esc('$base/monitoring');
    StringBuffer out = StringBuffer(
      '<section class="card sect"><h2>Add a tag</h2>'
      '<p class="note">An entry with one of these tags is always stored, also when '
      'the filter of production drops it. Use it to follow one user (<code>Auth:12</code>), '
      'one route or one job class.</p>'
      '<form class="form" method="post" action="$action">'
      '<input type="text" name="tag" placeholder="A tag, eg. Auth:12" required aria-label="Tag to monitor">'
      '<button class="btn primary">${Icons.eye}Monitor this tag</button></form></section>'
      '<section class="card sect"><h2>Now monitored<span class="n">${tags.length}</span></h2>',
    );
    if (tags.isEmpty) {
      out.write('<p class="note">No tag is monitored. Add one above.</p>');
    } else {
      out.write('<div class="chips">');
      for (String tag in tags.toList()..sort()) {
        out.write(
          '<span class="chip" title="${Html.esc(tag)}">${Html.esc(tag)}'
          '<form method="post" action="$action">'
          '<input type="hidden" name="tag" value="${Html.esc(tag)}">'
          '<input type="hidden" name="action" value="remove">'
          '<button aria-label="Stop monitoring ${Html.esc(tag)}" title="Stop monitoring">×</button>'
          '</form></span>',
        );
      }
      out.write('</div>');
    }
    out.write('</section>');
    return out.toString();
  }
}
