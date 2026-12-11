import 'dart:convert';

/// HTML helpers of the dashboard. Every value from an entry is
/// attacker-controlled (a path, a header, a body, SQL): it goes through
/// [esc] before it is printed, with no exception.
class Html {
  static const HtmlEscape _escape = HtmlEscape(
    HtmlEscapeMode(
      name: 'telescope',
      escapeLtGt: true,
      escapeQuot: true,
      escapeApos: true,
    ),
  );

  /// [value] as text that is safe in an element and in a quoted
  /// attribute
  static String esc(Object? value) => _escape.convert('${value ?? ''}');

  /// [value] as pretty JSON, escaped, in a `<pre>`
  static String pre(Object? value) {
    String text;
    if (value is String) {
      text = value;
    } else {
      try {
        text = const JsonEncoder.withIndent('  ').convert(value);
      } catch (_) {
        text = '$value';
      }
    }
    return '<pre>${esc(text)}</pre>';
  }

  /// a link, [href] built only from escaped parts
  static String a(String href, Object? text, {String cls = ''}) {
    String c = cls.isEmpty ? '' : ' class="$cls"';
    return '<a href="${esc(href)}"$c>${esc(text)}</a>';
  }

  /// a short badge, eg. a status or `slow`
  static String badge(Object? text, [String kind = '']) =>
      '<span class="badge $kind">${esc(text)}</span>';

  /// the whole page
  static String page({
    required String title,
    required String nav,
    required String body,
    int refresh = 0,
  }) {
    String meta = refresh > 0
        ? '<meta http-equiv="refresh" content="$refresh">'
        : '';
    return '''
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
$meta
<title>${esc(title)} - Telescope</title>
<style>$_css</style>
</head>
<body>
<header><strong>Telescope</strong>$nav</header>
<main>$body</main>
</body>
</html>
''';
  }

  static const String _css = '''
:root{--bg:#f7f7f9;--card:#fff;--text:#1f2328;--muted:#656d76;--line:#d8dee4;--accent:#4f46e5;--bad:#cf222e;--warn:#9a6700;--ok:#1a7f37}
@media (prefers-color-scheme:dark){:root{--bg:#0d1117;--card:#161b22;--text:#e6edf3;--muted:#8d96a0;--line:#30363d;--accent:#a5b4fc;--bad:#ff7b72;--warn:#e3b341;--ok:#56d364}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:14px/1.45 system-ui,-apple-system,Segoe UI,sans-serif}
header{display:flex;flex-wrap:wrap;gap:4px 14px;align-items:center;padding:10px 18px;background:var(--card);border-bottom:1px solid var(--line)}
header nav{display:flex;flex-wrap:wrap;gap:2px 10px}header form{display:inline;margin:0}
a{color:var(--accent);text-decoration:none}a:hover{text-decoration:underline}a.on{font-weight:600;text-decoration:underline}
main{padding:18px;max-width:1400px;margin:0 auto}
table{width:100%;border-collapse:collapse;background:var(--card);border:1px solid var(--line)}
th,td{text-align:left;padding:6px 10px;border-bottom:1px solid var(--line);vertical-align:top;overflow-wrap:anywhere}
th{color:var(--muted);font-weight:500}
pre{background:var(--card);border:1px solid var(--line);padding:10px;overflow:auto;max-height:480px;white-space:pre-wrap;overflow-wrap:anywhere;font:12px/1.4 ui-monospace,Menlo,Consolas,monospace}
code{font:12px ui-monospace,Menlo,Consolas,monospace}
h1{font-size:20px;margin:0 0 12px}h2{font-size:16px;margin:20px 0 8px}
.badge{display:inline-block;padding:0 6px;border-radius:9px;border:1px solid var(--line);font-size:12px}
.bad{color:var(--bad);border-color:var(--bad)}.warn{color:var(--warn);border-color:var(--warn)}.ok{color:var(--ok);border-color:var(--ok)}
.muted{color:var(--muted)}.bar{display:flex;gap:10px;align-items:center;margin-bottom:12px;flex-wrap:wrap}
input,button{font:inherit;padding:3px 8px;border:1px solid var(--line);background:var(--card);color:var(--text);border-radius:4px}
button{cursor:pointer}iframe{width:100%;height:480px;border:1px solid var(--line);background:#fff}
''';
}
