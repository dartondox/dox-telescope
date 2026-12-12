import 'package:dox_telescope/src/search_query.dart';

import 'dart:math';

import 'package:test/test.dart';

List<String> terms(String q) => <String>[
  for (SearchTerm t in SearchQuery.parse(q).terms) '$t',
];

void main() {
  test('spaces and commas split terms', () {
    expect(terms('method:get,path:/tel/  status:200 boom'), <String>[
      'method:get',
      'path:/tel/',
      'status:200',
      'boom',
    ]);
  });

  test('quotes make one term', () {
    SearchQuery q = SearchQuery.parse('"two words" path:"/a b,c"');
    expect(q.terms[0].value, 'two words');
    expect(q.terms[0].key, isNull);
    expect(q.terms[1].key, 'path');
    expect(q.terms[1].value, '/a b,c');
    expect(q.toString(), '"two words" path:"/a b,c"');
  });

  test('the split is at the first colon', () {
    SearchTerm t = SearchQuery.parse('path:/a:b').terms.single;
    expect(t.key, 'path');
    expect(t.value, '/a:b');
    // a URL stays a word
    expect(SearchQuery.parse('https://x.dev/a').terms.single.key, isNull);
    expect(SearchQuery.parse('url:https://x').terms.single.value, 'https://x');
  });

  test('a minus negates, a star at the end is a prefix', () {
    SearchTerm t = SearchQuery.parse('-status:5*').terms.single;
    expect(t.negate, isTrue);
    expect(t.prefix, isTrue);
    expect(t.value, '5');
    expect(SearchQuery.parse('-health').terms.single.negate, isTrue);
    // a minus alone is a word
    expect(SearchQuery.parse('-').terms.single.value, '-');
    // a star in a word is literal
    expect(SearchQuery.parse('a*').terms.single.value, 'a*');
  });

  test('an empty value or an odd key makes a plain word', () {
    expect(SearchQuery.parse('status:').terms.single.key, isNull);
    expect(SearchQuery.parse('st-atus:1').terms.single.key, isNull);
    expect(SearchQuery.parse("a'b:1").terms.single.key, isNull);
    expect(SearchQuery.parse('.a:1').terms.single.key, isNull);
    expect(SearchQuery.parse('a..b:1').terms.single.key, isNull);
    expect(
      SearchQuery.parse('headers.accept:json').terms.single.key,
      'headers.accept',
    );
    expect(SearchQuery.parse('"" , ,').terms, isEmpty);
  });

  test('a long input is capped: a long term is dropped, never cut', () {
    // a term that can not be shown whole is dropped, not searched cut
    expect(SearchQuery.parse('x' * 5000).terms, isEmpty);
    expect(
      SearchQuery.parse('${'a' * 300} b').terms.map((SearchTerm t) => t.value),
      <String>['b'],
    );
    expect(
      SearchQuery.parse('b ${'a' * 300}').terms.map((SearchTerm t) => t.value),
      <String>['b'],
    );
    expect(SearchQuery.parse('x' * 190).terms.single.value, hasLength(190));
    expect(
      SearchQuery.parse(List<String>.filled(50, 'w').join(',')).terms,
      hasLength(SearchQuery.maxTerms),
    );
  });

  test('the text of a query parses back to the same terms', () {
    Random r = Random(7);
    const List<String> chars = <String>[
      'a',
      'b',
      '-',
      '*',
      ':',
      ',',
      ' ',
      '"',
      r'\',
      '/',
      'é',
      '.',
    ];
    String show(SearchQuery q) => <String>[
      for (SearchTerm t in q.terms)
        '${t.negate}|${t.key}|${t.value}|${t.prefix}',
    ].join(' ; ');
    for (int n = 0; n < 3000; n++) {
      List<SearchTerm> terms = <SearchTerm>[
        for (int k = 0; k < 1 + r.nextInt(4); k++)
          () {
            String? key = <String?>[
              null,
              null,
              'status',
              'a.b',
              'k_1',
            ][r.nextInt(5)];
            String value = <String>[
              for (int c = 0; c < 1 + r.nextInt(6); c++)
                chars[r.nextInt(chars.length)],
            ].join();
            return SearchTerm(
              value,
              key: key,
              negate: r.nextBool(),
              prefix: key != null && r.nextBool(),
            );
          }(),
      ];
      SearchQuery q = SearchQuery(terms);
      String text = q.toString();
      expect(show(SearchQuery.parse(text)), show(q), reason: text);
    }
  });

  test('quoted text keeps its minus, quote and star', () {
    expect(SearchQuery.parse('"-foo"').terms.single.negate, isFalse);
    expect(SearchQuery.parse('"-foo"').toString(), '"-foo"');
    expect(SearchQuery.parse(r'"a\"b"').terms.single.value, 'a"b');
    expect(SearchQuery.parse(r'"a\"b"').toString(), r'"a\"b"');
    expect(SearchQuery.parse('path:"x*"').terms.single.prefix, isFalse);
    expect(SearchQuery.parse('path:"x*"*').terms.single.value, 'x*');
  });

  test('a query at the length cap still parses back the same', () {
    Random r = Random(11);
    const List<String> chars = <String>[
      'a',
      '-',
      '*',
      ':',
      ',',
      ' ',
      '"',
      r'\',
      's',
      't',
      'x',
    ];
    String show(SearchQuery q) => <String>[
      for (SearchTerm t in q.terms)
        '${t.negate}|${t.key}|${t.value}|${t.prefix}',
    ].join(' ; ');
    for (int n = 0; n < 3000; n++) {
      int length = 180 + r.nextInt(40);
      String raw = <String>[
        for (int c = 0; c < length; c++) chars[r.nextInt(chars.length)],
      ].join();
      SearchQuery q = SearchQuery.parse(raw);
      String text = q.toString();
      expect(
        text.length,
        lessThanOrEqualTo(SearchQuery.maxLength),
        reason: raw,
      );
      expect(show(SearchQuery.parse(text)), show(q), reason: raw);
    }
  });

  test('no text a database refuses gets through', () {
    expect(SearchQuery.parse('x\u0000y').terms.single.value, 'x�y');
    expect(SearchQuery.parse('a\ud800b').terms.single.value, 'a�b');
    expect(
      SearchQuery.parse('a\u0001b\u007fc').terms.map((SearchTerm t) => t.value),
      <String>['a', 'b', 'c'],
    );
  });

  test('review 12: quotes with line breaks, and a term at the raw cut', () {
    SearchQuery q = SearchQuery.parse('"x1\ny2"');
    expect(q.terms.single.value, 'x1 y2');
    expect(SearchQuery.parse(q.toString()).terms.single.value, 'x1 y2');
    // the cut runs through "hello": it is dropped, not searched as "hel"
    expect(SearchQuery.parse('${'a' * 1995} hello').terms, isEmpty);
    expect(
      SearchQuery.parse('ok ${'a' * 1994} hello').terms
          .map((SearchTerm t) => t.value),
      <String>['ok'],
    );
  });
}
