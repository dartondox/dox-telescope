import '../entry.dart';
import '../store.dart';
import '../telescope.dart';
import 'html.dart';

/// The HTML of each dashboard page. Every entry value goes through
/// `Html.esc` (or a helper that calls it).
class Views {
  Views(this.base);

  /// the dashboard path, like `/telescope`
  final String base;

  static String _time(StoredEntry e) {
    DateTime? t = e.createdAt;
    if (t == null) return '';
    String s = t.toIso8601String();
    return '${s.substring(0, 10)} ${s.substring(11, 19)}';
  }

  static String _s(Object? v) => v == null ? '' : '$v';

  static String _short(Object? v, [int max = 120]) {
    String s = _s(v).replaceAll(RegExp(r'\s+'), ' ');
    return s.length > max ? '${s.substring(0, max)}...' : s;
  }

  static String _status(Object? status) {
    int code = int.tryParse(_s(status)) ?? 0;
    String kind = code >= 500
        ? 'bad'
        : code >= 400
        ? 'warn'
        : 'ok';
    return Html.badge(status, kind);
  }

  String link(StoredEntry e) => '$base/${e.type?.slug}/${e.uuid}';

  /// the menu, with the types that have a watcher
  String nav(String current, bool paused) {
    StringBuffer out = StringBuffer('<nav>');
    for (EntryType t in EntryType.values) {
      if (!Telescope.watches(t)) continue;
      out.write(
        Html.a('$base/${t.slug}', t.title, cls: t.slug == current ? 'on' : ''),
      );
    }
    out.write(
      Html.a(
        '$base/monitoring',
        'Monitoring',
        cls: current == 'monitoring' ? 'on' : '',
      ),
    );
    out.write('</nav>');
    String back = '$base/${current.isEmpty ? 'requests' : current}';
    out.write(
      '<form method="post" action="${Html.esc('$base/pause')}">'
      '<input type="hidden" name="paused" value="${paused ? 0 : 1}">'
      '<input type="hidden" name="back" value="${Html.esc(back)}">'
      '<button>${paused ? 'Resume recording' : 'Pause recording'}</button>'
      '</form>'
      '<form method="post" action="${Html.esc('$base/clear')}">'
      '<button>Clear all entries</button></form>',
    );
    if (paused) out.write(Html.badge('paused', 'warn'));
    return out.toString();
  }

  /// the column names and the cells of one row of [type]
  static (List<String>, List<String> Function(StoredEntry)) _columns(
    EntryType type,
    Map<String, int> families,
  ) {
    return switch (type) {
      EntryType.request => (
        <String>['Verb', 'Path', 'Status', 'Duration'],
        (StoredEntry e) => <String>[
          Html.esc(e.content['method']),
          Html.esc(_short(e.content['uri'])),
          _status(e.content['status']),
          '${Html.esc(e.content['duration'])} ms',
        ],
      ),
      EntryType.query => (
        <String>['Query', 'Connection', 'Time'],
        (StoredEntry e) => <String>[
          '<code>${Html.esc(_short(e.content['sql']))}</code>',
          Html.esc(e.content['connection']),
          '${Html.esc(e.content['time'])} ms'
              '${e.content['slow'] == true ? ' ${Html.badge('slow', 'bad')}' : ''}',
        ],
      ),
      EntryType.exception => (
        <String>['Type', 'Message', 'Happened'],
        (StoredEntry e) => <String>[
          Html.esc(e.content['class']),
          Html.esc(_short(e.content['message'])),
          '${Html.esc(families[e.familyHash] ?? 1)} times',
        ],
      ),
      EntryType.log => (
        <String>['Level', 'Message'],
        (StoredEntry e) => <String>[
          Html.badge(e.content['level']),
          Html.esc(_short(e.content['message'])),
        ],
      ),
      EntryType.job => (
        <String>['Job', 'Queue', 'Status'],
        (StoredEntry e) => <String>[
          Html.esc(e.content['name']),
          Html.esc(e.content['queue']),
          _jobStatus(e.content['status']),
        ],
      ),
      _ => (
        <String>['Summary'],
        (StoredEntry e) => <String>[Html.esc(_short(_summary(e)))],
      ),
    };
  }

  static String _jobStatus(Object? status) {
    String s = _s(status);
    return Html.badge(
      s,
      s == 'failed'
          ? 'bad'
          : s == 'processed'
          ? 'ok'
          : 'warn',
    );
  }

  /// a line for a type with no own columns
  static String _summary(StoredEntry e) {
    for (String key in <String>[
      'summary',
      'name',
      'command',
      'key',
      'subject',
      'ability',
      'url',
      'model',
      'dump',
    ]) {
      Object? v = e.content[key];
      if (v != null) return '$v';
    }
    return _short(e.content);
  }

  String list(
    EntryType type,
    List<StoredEntry> entries, {
    required String tag,
    required int page,
    required bool hasMore,
    required Map<String, int> families,
  }) {
    var (List<String> heads, List<String> Function(StoredEntry) cells) =
        _columns(type, families);
    StringBuffer out = StringBuffer()
      ..write('<h1>${Html.esc(type.title)}</h1>')
      ..write(
        '<form class="bar" method="get">'
        '<input name="tag" placeholder="Search tag" value="${Html.esc(tag)}">'
        '<button>Search</button>'
        '<span class="muted">The list refreshes every 5 seconds.</span>'
        '</form>',
      )
      ..write('<table><tr>');
    for (String h in heads) {
      out.write('<th>${Html.esc(h)}</th>');
    }
    out.write('<th>Happened at (UTC)</th><th></th></tr>');
    if (entries.isEmpty) {
      out.write(
        '<tr><td colspan="${heads.length + 2}" class="muted">'
        'No entries.</td></tr>',
      );
    }
    for (StoredEntry e in entries) {
      out.write('<tr>');
      for (String cell in cells(e)) {
        out.write('<td>$cell</td>');
      }
      out.write(
        '<td class="muted">${Html.esc(_time(e))}</td>'
        '<td>${Html.a(link(e), 'Details')}</td></tr>',
      );
    }
    out.write('</table><p class="bar">');
    String q = tag.isEmpty ? '' : '&tag=${Uri.encodeQueryComponent(tag)}';
    String here = '$base/${type.slug}';
    if (page > 1) out.write(Html.a('$here?page=${page - 1}$q', 'Newer'));
    if (hasMore) out.write(Html.a('$here?page=${page + 1}$q', 'Older'));
    out.write('</p>');
    return out.toString();
  }

  String detail(
    StoredEntry entry,
    List<StoredEntry> batch,
    List<String> tags,
    int occurrences,
  ) {
    Map<String, Object?> c = entry.content;
    StringBuffer out = StringBuffer()
      ..write('<h1>${Html.esc(entry.type?.title)} details</h1>')
      ..write('<table>')
      ..write(_row('Time (UTC)', Html.esc(_time(entry))))
      ..write(_row('Batch', '<code>${Html.esc(entry.batchId)}</code>'));
    if (occurrences > 0) {
      out.write(_row('Happened', '${Html.esc(occurrences)} times'));
    }
    if (tags.isNotEmpty) {
      out.write(
        _row(
          'Tags',
          tags
              .map(
                (String t) => Html.a(
                  '$base/${entry.type?.slug}?tag=${Uri.encodeQueryComponent(t)}',
                  t,
                ),
              )
              .join(' '),
        ),
      );
    }
    List<String> blocks = <String>[];
    for (MapEntry<String, Object?> f in c.entries) {
      Object? v = f.value;
      bool big =
          v is Map ||
          v is List ||
          (v is String && (v.length > 120 || v.contains('\n')));
      if (f.key == 'html') continue;
      if (big) {
        blocks.add(f.key);
      } else if (f.key == 'status') {
        out.write(_row('status', _status(v)));
      } else {
        out.write(_row(f.key, Html.esc(v)));
      }
    }
    out.write('</table>');
    for (String key in blocks) {
      out.write('<h2>${Html.esc(key)}</h2>${Html.pre(c[key])}');
    }
    Object? html = c['html'];
    if (html is String) {
      // the mail runs in a sandbox with no script and no same origin:
      // its HTML can not reach the dashboard
      out.write(
        '<h2>Preview</h2><iframe sandbox="" referrerpolicy="no-referrer" '
        'srcdoc="${Html.esc(html)}"></iframe>',
      );
    }
    out.write(_related(entry, batch));
    return out.toString();
  }

  /// the other entries of the same request, job or command, by type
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
    StringBuffer out = StringBuffer('<h2>Related entries</h2><table>');
    for (EntryType type in EntryType.values) {
      List<StoredEntry> of = <StoredEntry>[
        for (StoredEntry e in others)
          if (e.type == type) e,
      ];
      if (of.isEmpty) continue;
      out.write(
        '<tr><th colspan="2">${Html.esc(type.title)} '
        '(${of.length})</th></tr>',
      );
      for (StoredEntry e in of) {
        String text = switch (type) {
          EntryType.query =>
            '<code>${Html.esc(_short(e.content['sql']))}</code> '
                '${Html.esc(e.content['time'])} ms'
                '${e.content['slow'] == true ? ' ${Html.badge('slow', 'bad')}' : ''}'
                '${(sqlCount[e.familyHash] ?? 0) > 1 ? ' ${Html.badge('duplicate', 'warn')}' : ''}',
          EntryType.request =>
            '${Html.esc(e.content['method'])} '
                '${Html.esc(_short(e.content['uri']))} '
                '${_status(e.content['status'])}',
          EntryType.exception =>
            '${Html.esc(e.content['class'])}: '
                '${Html.esc(_short(e.content['message']))}',
          EntryType.log =>
            '${Html.badge(e.content['level'])} '
                '${Html.esc(_short(e.content['message']))}',
          _ => Html.esc(_short(_summary(e))),
        };
        out.write(
          '<tr><td>$text</td><td>${Html.a(link(e), 'Details')}</td></tr>',
        );
      }
    }
    out.write('</table>');
    return out.toString();
  }

  static String _row(String name, String html) =>
      '<tr><th>${Html.esc(name)}</th><td>$html</td></tr>';

  String monitoring(Set<String> tags) {
    String action = Html.esc('$base/monitoring');
    StringBuffer out = StringBuffer()
      ..write('<h1>Monitoring</h1>')
      ..write(
        '<p class="muted">An entry with a monitored tag is always stored, '
        'also when the filter would drop it.</p>',
      )
      ..write(
        '<form class="bar" method="post" action="$action">'
        '<input name="tag" placeholder="Tag, like Auth:1" required>'
        '<button>Monitor</button></form><table>',
      );
    if (tags.isEmpty) {
      out.write('<tr><td class="muted">No monitored tags.</td></tr>');
    }
    for (String tag in tags.toList()..sort()) {
      out.write(
        '<tr><td>${Html.esc(tag)}</td><td>'
        '<form method="post" action="$action">'
        '<input type="hidden" name="tag" value="${Html.esc(tag)}">'
        '<input type="hidden" name="action" value="remove">'
        '<button>Stop</button></form></td></tr>',
      );
    }
    out.write('</table>');
    return out.toString();
  }
}
