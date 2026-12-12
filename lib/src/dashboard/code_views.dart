import 'dart:io' show File;

import 'html.dart';

/// A JSON value as a pretty-printed tree of coloured spans. Every key and
/// every value goes through `Html.esc`. Deep values stop at [maxDepth];
/// a long text is shown whole (the box scrolls).
class JsonView {
  static const int maxDepth = 12;
  static const String hidden = '********';

  static String render(Object? value) =>
      '<pre class="code json">${_value(value, 0)}</pre>';

  static String _value(Object? v, int depth) {
    if (v == null) return '<span class="j-l">null</span>';
    if (v is bool) return '<span class="j-l">$v</span>';
    if (v is num) return '<span class="j-n">${Html.esc(v)}</span>';
    if (v is String) {
      if (v == hidden) return '<span class="j-h">$hidden</span>';
      return '<span class="j-s">"${Html.esc(_quote(v))}"</span>';
    }
    if (depth >= maxDepth) return '<span class="j-cut">…</span>';
    String pad = '  ' * (depth + 1);
    String end = '  ' * depth;
    if (v is Map) {
      if (v.isEmpty) return '<span class="j-p">{}</span>';
      List<String> lines = <String>[
        for (MapEntry<Object?, Object?> e in v.entries)
          '$pad<span class="j-k">"${Html.esc(_quote('${e.key}'))}"</span>'
              '<span class="j-p">: </span>${_value(e.value, depth + 1)}',
      ];
      return '<span class="j-p">{</span>\n'
          '${lines.join('<span class="j-p">,</span>\n')}\n'
          '$end<span class="j-p">}</span>';
    }
    if (v is Iterable) {
      if (v.isEmpty) return '<span class="j-p">[]</span>';
      List<String> lines = <String>[
        for (Object? item in v) '$pad${_value(item, depth + 1)}',
      ];
      return '<span class="j-p">[</span>\n'
          '${lines.join('<span class="j-p">,</span>\n')}\n'
          '$end<span class="j-p">]</span>';
    }
    return '<span class="j-s">${Html.esc(v)}</span>';
  }

  /// the inside of a JSON string, with its escapes
  static String _quote(String s) {
    String json = Html.jsonText(s);
    return json.length >= 2 ? json.substring(1, json.length - 1) : s;
  }
}

/// SQL laid out for reading: keywords in capitals and coloured, a line
/// break before the main clauses. Strings, quoted names and parameters
/// keep their text. Every part goes through `Html.esc`.
class SqlView {
  static const Set<String> _keywords = <String>{
    'select',
    'from',
    'where',
    'and',
    'or',
    'not',
    'in',
    'is',
    'null',
    'like',
    'ilike',
    'between',
    'join',
    'left',
    'right',
    'inner',
    'outer',
    'full',
    'cross',
    'on',
    'as',
    'order',
    'group',
    'by',
    'having',
    'limit',
    'offset',
    'insert',
    'into',
    'values',
    'update',
    'set',
    'delete',
    'returning',
    'distinct',
    'union',
    'all',
    'case',
    'when',
    'then',
    'else',
    'end',
    'asc',
    'desc',
    'exists',
    'count',
    'create',
    'table',
    'drop',
    'alter',
    'with',
    'conflict',
    'do',
    'nothing',
    'ignore',
    'replace',
    'for',
    'begin',
    'commit',
    'rollback',
  };

  /// a line break comes before these (the first word of a clause)
  static const Set<String> _breaks = <String>{
    'from',
    'where',
    'join',
    'left',
    'right',
    'inner',
    'full',
    'cross',
    'order',
    'group',
    'having',
    'limit',
    'offset',
    'values',
    'set',
    'returning',
    'union',
    'on',
  };

  /// the words that stay on the line of the word before them
  static const Set<String> _joined = <String>{'join', 'outer'};

  static final RegExp _token = RegExp(
    r"""('(?:[^']|'')*'?)|("(?:[^"]|"")*"?)|(`[^`]*`?)|(@\w+|\$\d+|\?)|(\d+(?:\.\d+)?)|([A-Za-z_][A-Za-z0-9_]*)|(\s+)|(.)""",
    dotAll: true,
  );

  static String render(String sql) =>
      '<pre class="code sql">${format(sql)}</pre>';

  /// the SQL as markup
  static String format(String sql) {
    StringBuffer out = StringBuffer();
    String? last;
    bool lineStart = true;
    for (RegExpMatch m in _token.allMatches(sql)) {
      String text = m.group(0)!;
      if (m.group(7) != null) {
        // spaces: one space, unless a line break comes next
        if (!lineStart) out.write(' ');
        lineStart = false;
        continue;
      }
      if (m.group(1) != null || m.group(2) != null || m.group(3) != null) {
        String cls = m.group(1) != null ? 's' : '';
        out.write(
          cls.isEmpty
              ? Html.esc(text)
              : '<span class="$cls">${Html.esc(text)}</span>',
        );
      } else if (m.group(4) != null) {
        out.write('<span class="pa">${Html.esc(text)}</span>');
      } else if (m.group(5) != null) {
        out.write('<span class="nm">${Html.esc(text)}</span>');
      } else if (m.group(6) != null && _keywords.contains(text.toLowerCase())) {
        String word = text.toLowerCase();
        bool breakHere =
            _breaks.contains(word) &&
            !(_joined.contains(word) && _isJoinWord(last));
        if (breakHere && out.isNotEmpty) {
          // drop the space before the break
          String done = out.toString().trimRight();
          out
            ..clear()
            ..write(done)
            ..write('\n');
        }
        out.write('<span class="kw">${Html.esc(text.toUpperCase())}</span>');
        last = word;
        lineStart = false;
        continue;
      } else {
        out.write(Html.esc(text));
      }
      last = null;
      lineStart = false;
    }
    return out.toString();
  }

  static bool _isJoinWord(String? word) => const <String>{
    'left',
    'right',
    'inner',
    'full',
    'cross',
    'outer',
  }.contains(word);
}

/// A stack trace as a list of frames. Frames of the app stand out; the
/// frames of `dart:` and of packages are dimmed. Every part goes through
/// `Html.esc`.
class TraceView {
  /// the most frames shown; the rest is counted
  static const int maxFrames = 200;

  static final RegExp _vm = RegExp(r'^#(\d+)\s+(.+?)\s+\((.+)\)$');
  static final RegExp _terse = RegExp(r'^(\S+)\s+(\d+(?::\d+)?)\s+(.+)$');

  static String render(String trace, {String? appPackage}) {
    String? app = appPackage ?? rootPackage;
    List<String> lines = <String>[
      for (String l in trace.split('\n'))
        if (l.trim().isNotEmpty) l.trim(),
    ];
    if (lines.isEmpty) return '<p class="note">No stack trace.</p>';
    StringBuffer out = StringBuffer('<ol class="frames">');
    int i = 0;
    bool gap = false;
    for (String line in lines.take(maxFrames)) {
      if (line == '<asynchronous suspension>' ||
          line.startsWith('===== asynchronous gap')) {
        gap = true;
        continue;
      }
      if (gap && i > 0) out.write('<li class="gap" aria-hidden="true"></li>');
      gap = false;
      String fn = line;
      String at = '';
      RegExpMatch? vm = _vm.firstMatch(line);
      RegExpMatch? terse = vm == null ? _terse.firstMatch(line) : null;
      if (vm != null) {
        fn = vm.group(2)!;
        at = vm.group(3)!;
      } else if (terse != null) {
        fn = terse.group(3)!;
        at = '${terse.group(1)} ${terse.group(2)}';
      }
      String kind = kindOf(at.isEmpty ? line : at, app);
      out.write(
        '<li class="$kind"><span class="i num">${i++}</span><span>'
        '<span class="f">${Html.esc(fn)}</span><br>'
        '<span class="at">${Html.esc(at)}</span></span></li>',
      );
    }
    if (lines.length > maxFrames) {
      out.write(
        '<li class="lib"><span class="i">…</span>'
        '<span class="at">${lines.length - maxFrames} more lines</span></li>',
      );
    }
    out.write('</ol>');
    return out.toString();
  }

  /// `app` for a frame of the app itself, `lib` for the SDK and the
  /// packages. With no [app] package name, every `dox_` package counts
  /// as a package.
  static String kindOf(String at, String? app) {
    if (at.startsWith('dart:')) return 'lib';
    if (app != null && at.startsWith('package:$app/')) return 'app';
    if (at.startsWith('package:')) {
      return app == null && !at.startsWith('package:dox_') ? 'app' : 'lib';
    }
    return 'app';
  }

  /// the name in `pubspec.yaml` of the folder the app runs in
  static final String? rootPackage = _readRootPackage();

  static String? _readRootPackage() {
    try {
      String text = File('pubspec.yaml').readAsStringSync();
      return RegExp(
        r'^name:\s*([a-zA-Z0-9_]+)',
        multiLine: true,
      ).firstMatch(text)?.group(1);
    } catch (_) {
      return null;
    }
  }
}
