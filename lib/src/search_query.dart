import 'shaper.dart';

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
  SearchQuery(this.terms, {this.cut = false});

  /// the longest text of a query, as the search box shows it; a term
  /// that does not fit is dropped
  static const int maxLength = 200;

  /// the most characters of the input that are read
  static const int maxRawLength = 2000;

  /// the most terms used; the rest are dropped
  static const int maxTerms = 8;

  /// a key that may name a field: letters, digits, `_`, and dots
  /// between parts (`headers.accept`)
  static final RegExp validKey = RegExp(r'^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$');

  final List<SearchTerm> terms;

  /// true when [parse] dropped a part of the input: it was too long, or
  /// it had more than [maxTerms] terms
  final bool cut;

  bool get isEmpty => terms.isEmpty;

  /// the terms of [input]
  static SearchQuery parse(String? input) {
    // split first (a long term is dropped whole below, never cut), and
    // no text a database refuses: NUL, a lone surrogate, a control
    // character (they become a space or U+FFFD)
    String text = input ?? '';
    bool cut = text.length > maxRawLength;
    if (cut) {
      // a term the cut runs through is dropped, not searched shorter
      bool inTerm = !_isSeparator(text.codeUnitAt(maxRawLength));
      text = text.substring(0, maxRawLength);
      if (inTerm) {
        int last = text.length - 1;
        while (last >= 0 && !_isSeparator(text.codeUnitAt(last))) {
          last--;
        }
        text = last < 0 ? '' : text.substring(0, last);
      }
    }
    text = Shaper.safeText(text.replaceAll(RegExp('[\\x01-\\x1f\\x7f]'), ' '));
    List<SearchTerm> terms = <SearchTerm>[];
    int i = 0;
    while (i < text.length && terms.length < maxTerms) {
      while (i < text.length && _isSeparator(text.codeUnitAt(i))) {
        i++;
      }
      if (i >= text.length) break;
      // one token: its text, where its first quoted part starts, and
      // whether it ends in a quoted part
      StringBuffer token = StringBuffer();
      int? quoteAt;
      bool endsQuoted = false;
      while (i < text.length && !_isSeparator(text.codeUnitAt(i))) {
        if (text[i] == '"') {
          quoteAt ??= token.length;
          i++;
          while (i < text.length && text[i] != '"') {
            // inside quotes a backslash keeps the next character
            if (text[i] == r'\' && i + 1 < text.length) i++;
            token.write(text[i]);
            i++;
          }
          i++;
          endsQuoted = true;
        } else {
          token.write(text[i]);
          i++;
          endsQuoted = false;
        }
      }
      SearchTerm? t = _term(token.toString(), quoteAt, endsQuoted);
      if (t != null) terms.add(t);
    }
    for (; i < text.length && !cut; i++) {
      cut = !_isSeparator(text.codeUnitAt(i));
    }
    // the text of the query (quotes and escapes added) must fit the cap
    // too, so the next page parses to the same terms: a term that does
    // not fit is dropped whole, the others stay
    List<SearchTerm> kept = <SearchTerm>[];
    int length = 0;
    for (SearchTerm t in terms) {
      int add = _show(t).length + (kept.isEmpty ? 0 : 1);
      if (length + add > maxLength) continue;
      kept.add(t);
      length += add;
    }
    return SearchQuery(kept, cut: cut || kept.length < terms.length);
  }

  static bool _isSeparator(int c) =>
      c == 0x20 || c == 0x2C || c == 0x09 || c == 0x0A || c == 0x0D;

  /// a term of [token]: its quoted part ([quoteAt] on) is plain text, so
  /// a `-`, a `:` or a `*` in it means nothing
  static SearchTerm? _term(String token, int? quoteAt, bool endsQuoted) {
    String t = token;
    int? q = quoteAt;
    bool negate = false;
    if (t.length > 1 && t.startsWith('-') && (q == null || q > 0)) {
      negate = true;
      t = t.substring(1);
      if (q != null) q--;
    }
    int colon = t.indexOf(':');
    if (colon > 0 && (q == null || colon < q)) {
      String key = t.substring(0, colon);
      String value = t.substring(colon + 1);
      bool quoted = q != null;
      bool prefix = false;
      if (!endsQuoted && value.endsWith('*')) {
        prefix = true;
        value = value.substring(0, value.length - 1);
      }
      if (validKey.hasMatch(key) &&
          value.isNotEmpty &&
          (quoted || !value.startsWith('//'))) {
        return SearchTerm(value, key: key, negate: negate, prefix: prefix);
      }
    }
    return t.isEmpty ? null : SearchTerm(t, negate: negate);
  }

  /// the search text of the field term `key:value`, quoted when needed
  static String field(String key, Object? value) =>
      _show(SearchTerm('$value', key: key));

  /// the query as text again, for the search box and the links; [parse]
  /// gives the same terms back
  @override
  String toString() => terms.map(_show).join(' ');

  static String _show(SearchTerm t) {
    String v = t.value;
    // quoted when the text would read as something else
    bool quote =
        v.contains(RegExp(r'[\s,:"]')) ||
        (t.key == null && v.startsWith('-')) ||
        (t.key != null && v.startsWith('//')) ||
        v.endsWith('*');
    String value = quote
        ? '"${v.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"'
        : v;
    return '${t.negate ? '-' : ''}${t.key == null ? '' : '${t.key}:'}'
        '$value${t.prefix ? '*' : ''}';
  }
}
