import 'package:dox_telescope/src/search_query.dart';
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

  test('a long input is capped', () {
    expect(
      SearchQuery.parse('x' * 5000).terms.single.value,
      hasLength(SearchQuery.maxLength),
    );
    expect(
      SearchQuery.parse(List<String>.filled(50, 'w').join(',')).terms,
      hasLength(SearchQuery.maxTerms),
    );
  });
}
