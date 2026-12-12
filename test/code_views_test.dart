import 'package:dox_telescope/src/dashboard/code_views.dart';
import 'package:dox_telescope/src/dashboard/html.dart';
import 'package:test/test.dart';

const String evil = 'x"onmouseover=alert(1) <script>alert(1)</script>\'';

void expectSafe(String html) {
  expect(html, isNot(contains('<script')));
  expect(html, isNot(contains('"onmouseover')));
  expect(html, isNot(contains("'")));
}

String plain(String html) => html.replaceAll(RegExp('<[^>]+>'), '');

void main() {
  group('JsonView', () {
    test('colours each kind of value and escapes keys and strings', () {
      String html = JsonView.render(<String, Object?>{
        evil: evil,
        'n': 1.5,
        'b': true,
        'z': null,
        'list': <Object?>[evil, 2],
        'token': '********',
      });
      expectSafe(html);
      expect(html, contains('<span class="j-k">"x\\&quot;onmouseover'));
      expect(html, contains('<span class="j-n">1.5</span>'));
      expect(html, contains('<span class="j-l">true</span>'));
      expect(html, contains('<span class="j-l">null</span>'));
      expect(html, contains('<span class="j-h">********</span>'));
    });

    test('stops deep nesting', () {
      Object? deep = evil;
      for (int i = 0; i < 100; i++) {
        deep = <String, Object?>{'k': deep};
      }
      String html = JsonView.render(deep);
      expectSafe(html);
      expect(html, contains('<span class="j-cut">…</span>'));
      expect(RegExp('class="j-k"').allMatches(html).length, JsonView.maxDepth);
    });

    test('keeps a very long value whole, escaped', () {
      String long = '<b>${'a' * 200000}</b>';
      String html = JsonView.render(<String, Object?>{'v': long});
      expect(html, contains('&lt;b&gt;${'a' * 200000}&lt;/b&gt;'));
      expect(html, isNot(contains('<b>')));
    });

    test('shows control characters as JSON escapes', () {
      String html = JsonView.render('a\nb\u0000');
      expect(html, contains(r'a\nb\u0000'));
    });
  });

  group('SqlView', () {
    test('puts keywords in capitals and breaks before clauses', () {
      expect(
        plain(
          SqlView.format(
            'select * from users where id = ? order by name limit 5',
          ),
        ),
        'SELECT *\nFROM users\nWHERE id = ?\nORDER BY name\nLIMIT 5',
      );
    });

    test('keeps strings and quoted names as they are', () {
      String html = SqlView.render(
        "select \"from\" from t where a = 'where x' and b = \$1",
      );
      expect(html, contains('&quot;from&quot;'));
      expect(html, contains('<span class="s">&#39;where x&#39;</span>'));
      expect(html, contains('<span class="pa">\$1</span>'));
      expect(
        RegExp('<span class="kw">FROM</span>').allMatches(html),
        hasLength(1),
      );
    });

    test('a LEFT JOIN stays on one line', () {
      expect(
        plain(SqlView.format('select a from t left join u on t.id = u.id')),
        contains('\nLEFT JOIN u\nON t.id = u.id'),
      );
    });

    test('escapes hostile text', () {
      String html = SqlView.render(
        "select '$evil', \"$evil\" from `<script>` where x = @p<script>",
      );
      expect(html, isNot(contains('<script')));
      expect(html, isNot(contains('"onmouseover')));
    });

    test('a 64 KB query is formatted fast', () {
      String sql = List<String>.filled(
        3000,
        'select a from t where b = 1 and c = 2',
      ).join(' union ');
      expect(sql.length, greaterThan(64 * 1024));
      Stopwatch w = Stopwatch()..start();
      String html = SqlView.format(sql);
      expect(w.elapsedMilliseconds, lessThan(300));
      expect('\n'.allMatches(html).length, greaterThan(5000));
    });

    test('a very long query stays whole', () {
      String sql =
          'select ${List<String>.filled(5000, 'col').join(', ')} from t';
      String html = SqlView.render(sql);
      expect(RegExp('col').allMatches(html), hasLength(5000));
    });
  });

  group('TraceView', () {
    const String trace =
        '#0      Foo.bar (package:my_app/foo.dart:10:5)\n'
        '<asynchronous suspension>\n'
        '#1      _chain (package:dox_core/http/x.dart:1:2)\n'
        '#2      main (dart:async/zone.dart:3:4)\n'
        '#3      run (file:///app/bin/server.dart:7:1)\n';

    test('marks the frames of the app and dims the packages', () {
      String html = TraceView.render(trace, appPackage: 'my_app');
      expect(
        RegExp('<li class="(app|lib|gap)"')
            .allMatches(html)
            .map((RegExpMatch m) => m.group(1))
            .toList(),
        <String>['app', 'gap', 'lib', 'lib', 'app'],
      );
      expect(html, contains('<span class="f">Foo.bar</span>'));
    });

    test('a file of the app that has "dart:" in its name is the app', () {
      expect(
        TraceView.kindOf('file:///x/telescope_test.dart:28:5', 'other'),
        'app',
      );
    });

    test('escapes hostile frames and stops after maxFrames', () {
      String html = TraceView.render(
        List<String>.filled(500, '#0 $evil ($evil)').join('\n'),
      );
      expect(html, isNot(contains('<script')));
      expect(html, isNot(contains('"onmouseover')));
      expect(html, contains('${500 - TraceView.maxFrames} more lines'));
    });

    test('long hostile lines finish fast', () {
      Stopwatch watch = Stopwatch()..start();
      for (String line in <String>[
        '#0 ${' ' * 16000}x',
        '#0 ${' (' * 8000}',
        '#0 f${' (' * 8000})',
        'a ${' ' * 16000}1:2',
        '${'x' * 1000000} 1:2 f',
      ]) {
        String html = TraceView.render(line);
        expect(html, contains('<ol class="frames">'));
      }
      expect(watch.elapsedMilliseconds, lessThan(500));
      // a usual frame still parses
      expect(TraceView.parse('#12     Foo.bar (package:a/b.dart:1:2)'), (
        'Foo.bar',
        'package:a/b.dart:1:2',
      ));
      expect(TraceView.parse('package:a/b.dart 10:3   Foo.bar'), (
        'Foo.bar',
        'package:a/b.dart 10:3',
      ));
      expect(TraceView.parse('#0 nothing here'), isNull);
    });

    test('an empty trace says so', () {
      expect(TraceView.render(''), contains('No stack trace'));
    });
  });

  test('a key-value list breaks a value at commas, never escaping less', () {
    String html = Html.keyValues(<Object?, Object?>{
      'access-control-allow-methods': 'GET,POST,PUT',
      'evil': '<b>a;b/c</b>',
    });
    expect(html, contains('GET,<wbr>POST,<wbr>PUT'));
    expect(html, contains('&lt;b&gt;a;<wbr>b/<wbr>c&lt;/<wbr>b&gt;'));
    expect(html, isNot(contains('<b>')));
  });
}
