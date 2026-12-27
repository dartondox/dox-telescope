import 'package:dox_convert/dox_convert.dart';

import 'css.dart';

/// HTML helpers and the small parts the pages are made of. Every value
/// from an entry is attacker-controlled (a path, a header, a body, SQL):
/// it goes through [esc] before it is printed, in text and in
/// attributes, with no exception. The helpers that take text call [esc]
/// themselves; the ones that take `html` get markup that was built from
/// escaped parts.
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

  /// a link with [text]; [href] built only from escaped parts
  static String a(String href, Object? text, {String cls = ''}) {
    String c = cls.isEmpty ? '' : ' class="$cls"';
    return '<a href="${esc(href)}"$c>${esc(text)}</a>';
  }

  /// a pill: [kind] is ok, warn, err, info or empty
  static String pill(Object? text, [String kind = '', String extra = '']) =>
      '<span class="${'pill $kind $extra'.trim()}">${esc(text)}</span>';

  /// the pill of an HTTP status, coloured by its class
  static String status(Object? status) {
    int code = int.tryParse('${status ?? ''}') ?? 0;
    String kind = code >= 500
        ? 'err'
        : code >= 400
        ? 'warn'
        : code >= 300
        ? 'info'
        : code > 0
        ? 'ok'
        : '';
    return pill(status ?? '-', kind, 'num');
  }

  /// the pill of an HTTP method
  static String method(Object? method) {
    String m = '${method ?? ''}'.toUpperCase();
    String kind = switch (m) {
      'GET' || 'HEAD' => 'info',
      'POST' => 'ok',
      'PUT' || 'PATCH' => 'warn',
      'DELETE' => 'err',
      _ => '',
    };
    return pill(m, kind, 'm');
  }

  /// a definition grid of the key facts; values are markup
  static String facts(List<(String, String)> rows) {
    StringBuffer out = StringBuffer('<dl class="facts">');
    for (var (String name, String html) in rows) {
      if (html.isEmpty) continue;
      String cls = name == 'Tags' ? ' class="all"' : '';
      out.write('<div$cls><dt>${esc(name)}</dt><dd>$html</dd></div>');
    }
    out.write('</dl>');
    return out.toString();
  }

  /// key and value lines, for headers and bindings; values are text
  static String keyValues(Map<Object?, Object?> map) {
    if (map.isEmpty) return '<p class="note">None.</p>';
    StringBuffer out = StringBuffer('<dl class="kv">');
    map.forEach((Object? k, Object? v) {
      out.write(
        '<div><dt>${esc(k)}</dt><dd>'
        '${v is String && v == '********' ? '<span class="j-h">********</span>' : breakable(v is String ? v : jsonText(v))}'
        '</dd></div>',
      );
    });
    out.write('</dl>');
    return out.toString();
  }

  /// [text] escaped, with a break chance after each `,`, `;` and `/`, so
  /// a narrow column breaks a value there before inside a word
  static String breakable(String text) => text.splitMapJoin(
    RegExp('[,;/]'),
    onMatch: (Match m) => '${esc(m[0])}<wbr>',
    onNonMatch: esc,
  );

  static String jsonText(Object? v) {
    try {
      return const JsonEncoder().convert(v);
    } catch (_) {
      return '$v';
    }
  }

  /// Tabs with no script: one radio input per tab. [tabs] are a label
  /// (text), a count (or null) and the markup of the panel.
  static String tabs(
    String name,
    List<(String, int?, String)> tabs, {
    bool flush = false,
  }) {
    if (tabs.isEmpty) return '';
    String id = esc(name);
    StringBuffer inputs = StringBuffer();
    StringBuffer bar = StringBuffer('<div class="tabbar" role="tablist">');
    StringBuffer panels = StringBuffer('<div class="panels">');
    for (int i = 0; i < tabs.length; i++) {
      var (String label, int? count, String html) = tabs[i];
      inputs.write(
        '<input type="radio" name="$id" id="$id-$i"${i == 0 ? ' checked' : ''}>',
      );
      String n = count == null ? '' : '<b class="n">${esc(count)}</b>';
      bar.write('<label for="$id-$i">${esc(label)}$n</label>');
      panels.write('<div class="panel${flush ? ' flush' : ''}">$html</div>');
    }
    bar.write('</div>');
    panels.write('</div>');
    return '<div class="tabs">$inputs$bar$panels</div>';
  }

  /// the rules that show the checked tab, for up to [max] tabs
  static String tabRules([int max = 20]) {
    StringBuffer out = StringBuffer();
    for (int k = 1; k <= max; k++) {
      String input = '.tabs>input:nth-of-type($k)';
      out
        ..write(
          '$input:checked~.tabbar label:nth-of-type($k)'
          '{color:var(--ink);border-bottom-color:var(--accent)}',
        )
        ..write(
          '$input:focus-visible~.tabbar label:nth-of-type($k)'
          '{outline:2px solid var(--accent);outline-offset:-2px}',
        )
        ..write('$input:checked~.panels>.panel:nth-of-type($k){display:block}');
    }
    return out.toString();
  }

  static final String _css = dashboardCss.replaceFirst('TABRULES', tabRules());

  /// the whole page
  static String page({
    required String title,
    required String rail,
    required String top,
    required String body,
    String banner = '',
    int refresh = 0,
    String theme = '',
  }) {
    String meta = refresh > 0
        ? '<meta http-equiv="refresh" content="$refresh">'
        : '';
    return '''
<!DOCTYPE html>
<html lang="en"${theme == 'light' || theme == 'dark' ? ' data-theme="$theme"' : ''}>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<meta name="color-scheme" content="${theme == 'light' || theme == 'dark' ? theme : 'light dark'}">
$meta
<title>${esc(title)} · Telescope</title>
<style>$_css</style>
</head>
<body>
<div class="shell">
<aside class="rail">$rail</aside>
<div class="main">
<header class="top">$top</header>
$banner
<main class="content">$body</main>
</div>
</div>
</body>
</html>
''';
  }
}
