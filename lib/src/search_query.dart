/// One term of a search: a word, or a `key:value` field term.
class SearchTerm {
  const SearchTerm(
    this.value, {
    this.key,
    this.negate = false,
    this.prefix = false,
  });

  /// the field key (`status` in `status:500`), null for a plain word
  final String? key;

  /// the text to find, never empty
  final String value;

  /// `-` before the term: the entry must not match it
  final bool negate;

  /// `*` at the end of a field value: the field starts with [value]
  final bool prefix;

  @override
  String toString() =>
      '${negate ? '-' : ''}${key == null ? '' : '$key:'}$value${prefix ? '*' : ''}';
}

/// A search typed into the dashboard, as terms. All terms must match.
///
/// - Terms are split at spaces and commas: `method:get,status:200 boom`.
/// - `"two words"` is one term; so is `path:"/a b"`.
/// - `key:value` is a field term; the split is at the first colon, so
///   `path:/a:b` has the value `/a:b`. A value that starts with `//`
///   (`https://x`) keeps the whole term a plain word.
/// - A `-` before a term negates it. A `*` at the end of a field value
///   matches the start of the field.
class SearchQuery {
  SearchQuery(this.terms);

  /// the longest text read; the rest is cut
  static const int maxLength = 200;

  /// the most terms used; the rest are dropped
  static const int maxTerms = 8;

  /// a key that may name a field: letters, digits, `_`, and dots
  /// between parts (`headers.accept`)
  static final RegExp validKey = RegExp(r'^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$');

  final List<SearchTerm> terms;

  bool get isEmpty => terms.isEmpty;

  /// the terms of [input]
  static SearchQuery parse(String? input) {
    String text = input ?? '';
    if (text.length > maxLength) text = text.substring(0, maxLength);
    List<String> raw = <String>[];
    StringBuffer token = StringBuffer();
    bool quoted = false;
    for (int i = 0; i < text.length; i++) {
      String ch = text[i];
      if (ch == '"') {
        quoted = !quoted;
        token.write(ch);
      } else if (!quoted &&
          (ch == ' ' || ch == ',' || ch == '\t' || ch == '\n' || ch == '\r')) {
        if (token.isNotEmpty) raw.add(token.toString());
        token.clear();
      } else {
        token.write(ch);
      }
    }
    if (token.isNotEmpty) raw.add(token.toString());
    List<SearchTerm> terms = <SearchTerm>[];
    for (String r in raw) {
      SearchTerm? t = _term(r);
      if (t != null) terms.add(t);
      if (terms.length == maxTerms) break;
    }
    return SearchQuery(terms);
  }

  static SearchTerm? _term(String raw) {
    String t = raw;
    bool negate = false;
    if (t.length > 1 && t.startsWith('-')) {
      negate = true;
      t = t.substring(1);
    }
    int colon = t.indexOf(':');
    if (colon > 0) {
      String key = t.substring(0, colon);
      String value = _unquote(t.substring(colon + 1));
      bool prefix = false;
      if (value.endsWith('*')) {
        prefix = true;
        value = value.substring(0, value.length - 1);
      }
      if (validKey.hasMatch(key) &&
          value.isNotEmpty &&
          !value.startsWith('//')) {
        return SearchTerm(value, key: key, negate: negate, prefix: prefix);
      }
    }
    String value = _unquote(t);
    return value.isEmpty ? null : SearchTerm(value, negate: negate);
  }

  /// [s] without its quotes (`"a b"` is `a b`)
  static String _unquote(String s) =>
      s.length >= 2 && s.startsWith('"') && s.endsWith('"')
      ? s.substring(1, s.length - 1)
      : s.replaceAll('"', '');

  /// the search text of the field term `key:value`, quoted when needed
  static String field(String key, Object? value) =>
      _show(SearchTerm('$value', key: key));

  /// the query as text again, for the search box
  @override
  String toString() => terms.map(_show).join(' ');

  static String _show(SearchTerm t) {
    String v = t.value;
    // quoted when the text would split or read as a field term
    bool quote = v.contains(RegExp(r'[\s,:]'));
    String value = '${quote ? '"$v"' : v}${t.prefix ? '*' : ''}';
    return '${t.negate ? '-' : ''}${t.key == null ? '' : '${t.key}:'}$value';
  }
}
