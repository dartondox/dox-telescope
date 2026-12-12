import 'package:dox_telescope/src/dashboard/css.dart';
import 'package:test/test.dart';

/// the selector lists of the innermost rules of [css]
List<String> selectors(String css) {
  String text = css.replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '');
  return <String>[
    for (RegExpMatch m in RegExp(r'([^{}]+)\{[^{}]*\}').allMatches(text))
      m.group(1)!.trim(),
  ];
}

/// the parts of [list] split at the commas outside parentheses
List<String> parts(String list) {
  List<String> out = <String>[];
  int depth = 0;
  int from = 0;
  for (int i = 0; i < list.length; i++) {
    String c = list[i];
    if (c == '(') depth++;
    if (c == ')') depth--;
    if (c == ',' && depth == 0) {
      out.add(list.substring(from, i));
      from = i + 1;
    }
  }
  out.add(list.substring(from));
  return out;
}

void main() {
  test('a :has() selector never shares a rule with another selector', () {
    // a browser without :has() drops a whole rule with one; inside :is()
    // or :where() it is forgiven
    for (String list in selectors(dashboardCss)) {
      List<String> p = parts(list);
      if (p.length < 2) continue;
      for (String one in p) {
        String bare = one.replaceAll(
          RegExp(r':(is|where)\((?:[^()]|\([^()]*\))*\)'),
          '',
        );
        expect(bare, isNot(contains(':has(')), reason: list);
      }
    }
  });

  test('the plain path opens a pane and a group with no :has()', () {
    List<String> all = selectors(dashboardCss);
    expect(all, contains('.sel:checked+.tr-row+.pane'));
    expect(all, contains('.sel:checked+.tr-row'));
    expect(all, contains('.gt:checked~.kids'));
  });

  test('the pane stays in its cell; its body scrolls; keys stack in it', () {
    String css = dashboardCss;
    expect(css, contains('.pane{display:none;align-self:stretch;'));
    expect(RegExp(r'\.pane\{[^}]*overflow:clip').hasMatch(css), isTrue);
    expect(RegExp(r'\.pn-in\{[^}]*max-height:min\(100%').hasMatch(css), isTrue);
    expect(RegExp(r'\.pn-body\{[^}]*overflow-y:auto').hasMatch(css), isTrue);
    expect(RegExp(r'\.pn-body\{[^}]*min-height:0').hasMatch(css), isTrue);
    expect(css, contains('.pn-body .kv{grid-template-columns:minmax(0,1fr)}'));
  });
}
