import 'package:dox_convert/dox_convert.dart';
import 'package:dox_orm/dox_orm.dart' show Model;

/// Makes the content of an entry safe to store. Not exported.
///
/// - JSON values only: other objects become their text.
/// - the values of hidden field names are `********`, at any depth
/// - a text is cut to [maxValueBytes]
/// - the whole content is at most [maxEntryBytes] of UTF-8 JSON: when
///   the budget is used up, the rest of a map or a list is left out and
///   a `...` key or item says how many
class Shaper {
  Shaper({
    required this.hiddenFields,
    required this.maxValueBytes,
    required this.maxEntryBytes,
    this.urlMask,
  }) : _left = maxEntryBytes;

  /// masks the secrets of a URL text; used for the values of [urlKeys]
  final String Function(String url)? urlMask;

  /// keys whose text value is a URL: its query secrets are hidden
  static const Set<String> urlKeys = <String>{
    'url',
    'uri',
    'href',
    'link',
    'redirect',
    'redirect_url',
    'redirect_uri',
    'return_url',
    'callback_url',
    'location',
    'referer',
  };

  /// The memory that the input of the last [shape] takes, about: two
  /// bytes a character, and a little for each map, list and value. It is
  /// counted on the walk, so the parts that the walk left out (past the
  /// budget) are not in it: then [truncated] is true.
  int rawBytes = 0;

  /// true when the last [shape] left out a part of the input or could
  /// not count it (too deep, a model, an object of its own), so
  /// [rawBytes] is not its size; a cut text still counts whole
  bool truncated = false;

  /// field names in lower case
  final Set<String> hiddenFields;
  final int maxValueBytes;
  final int maxEntryBytes;

  int _left;

  /// true on the second walk of [shape]: the texts are counted with their
  /// JSON escapes
  bool _countEscapes = false;

  /// the UTF-8 bytes of the JSON of the last [shape], about
  int get used => maxEntryBytes - _left;

  static const String hidden = '********';

  /// the field of an entry that is no value of the app: the search does
  /// not find it
  static const String noSearchKey = '_replay';

  /// the JSON of the last [shape]: it is stored as it is
  String json = '{}';

  /// the values of the last [shape] in lower case, one a line, for the
  /// word search: no key names, so a word matches what the entry says,
  /// not the name of a field. Folded in Dart, so the case of every
  /// letter folds the same on every database.
  String searchText = '';

  /// the most characters of [searchText]
  static const int maxSearchText = 16 * 1024;

  /// the safe copy of [content]. Its JSON ([json]) is never longer than
  /// [maxEntryBytes] UTF-8 bytes; [used] is its real size.
  Map<String, Object?> shape(Map<String, Object?> content) {
    JsonEncoder encoder = const JsonEncoder();
    _left = maxEntryBytes;
    rawBytes = 0;
    truncated = false;
    Map<String, Object?> out = _map(content, 0);
    searchText = valuesText(out);
    String text = encoder.convert(out);
    int size = utf8Length(text);
    if (size <= maxEntryBytes) {
      json = text;
      _left = maxEntryBytes - size;
      return out;
    }
    // the estimate was too low: the texts have many escapes, like JSON in
    // a query value. Walk again and count them, so only the largest texts
    // are cut and the short fields stay.
    int raw = rawBytes;
    _countEscapes = true;
    // room for the notes of the cuts
    _left = maxEntryBytes - 1024;
    out = _map(content, 0);
    _countEscapes = false;
    rawBytes = raw;
    truncated = true;
    text = encoder.convert(out);
    size = utf8Length(text);
    if (size <= maxEntryBytes) {
      json = text;
      searchText = valuesText(out);
      _left = maxEntryBytes - size;
      return out;
    }
    // still too long: keep a preview. It is escaped again in the JSON, so
    // cut until the encoded result fits.
    int room = maxEntryBytes - 64;
    while (true) {
      Map<String, Object?> cut = <String, Object?>{
        'truncated': true,
        'preview': cutBytes(text, room < 0 ? 0 : room),
      };
      String encoded = encoder.convert(cut);
      int bytes = utf8Length(encoded);
      if (bytes <= maxEntryBytes || room <= 0) {
        truncated = true;
        json = encoded;
        // the page shows only the preview: so does the search
        searchText = valuesText(cut);
        _left = maxEntryBytes - bytes;
        return cut;
      }
      room -= bytes - maxEntryBytes + 16;
    }
  }

  /// the values (not the keys) of [shaped], in lower case, one a line,
  /// cut to [maxSearchText] characters
  static String valuesText(Object? shaped) {
    StringBuffer out = StringBuffer();
    void walk(Object? v) {
      if (out.length >= maxSearchText) return;
      if (v is Map) {
        for (Object? item in v.values) {
          walk(item);
        }
      } else if (v is Iterable) {
        for (Object? item in v) {
          walk(item);
        }
      } else if (v != null) {
        out
          ..write('$v'.toLowerCase())
          ..write('\n');
      }
    }

    if (shaped is Map && shaped.containsKey(noSearchKey)) {
      walk(<Object?, Object?>{...shaped}..remove(noSearchKey));
    } else {
      walk(shaped);
    }
    String text = out.toString();
    if (text.length <= maxSearchText) return text;
    int end = maxSearchText;
    int last = text.codeUnitAt(end - 1);
    if (last >= 0xD800 && last <= 0xDBFF) end--;
    return text.substring(0, end);
  }

  /// [value] alone, with the same rules (for a part of an entry)
  Object? value(Object? value) => _value(value, 0);

  Object? _value(Object? value, int depth) {
    rawBytes += 16;
    if (value == null || value is bool || value is num) {
      // the second walk counts the real length: a long id is 20 bytes
      _left -= _countEscapes ? '$value'.length + 1 : 6;
      if (value is double && !value.isFinite) {
        _left -= 2; // stored as text: its quotes
        return '$value';
      }
      return value;
    }
    if (value is String) {
      rawBytes += 2 * value.length;
      return _text(value);
    }
    // the raw parts that are not counted (too deep, the raw model, an
    // object of its own) make the entry too big to keep raw
    if (depth > 12) {
      truncated = true;
      return _text('[too deep]');
    }
    if (value is Map) return _map(value, depth);
    if (value is Iterable) return _list(value, depth);
    if (value is DateTime) return _text(value.toIso8601String());
    truncated = true;
    // its own JSON: toJson() leaves out the hidden columns
    if (value is Model) return _map(value.toJson(), depth);
    return _text('$value');
  }

  /// [text] as every JSON type of the databases takes it: no NUL
  /// (Postgres `jsonb` refuses `\u0000`) and well formed UTF-16 (Postgres
  /// and MySQL refuse a lone surrogate). Both become U+FFFD. One pass;
  /// the text is copied only when it has one of them.
  ///
  /// The rest of the JSON is safe already: the other control characters
  /// are escaped, NaN and Infinity become text in [_value], the depth
  /// stops at 12 (MySQL allows 100), and a map has each key once.
  static String safeText(String text) {
    StringBuffer? out;
    int from = 0;
    for (int i = 0; i < text.length; i++) {
      int c = text.codeUnitAt(i);
      bool bad;
      int width = 1;
      if (c == 0) {
        bad = true;
      } else if (c >= 0xD800 && c <= 0xDBFF) {
        int next = i + 1 < text.length ? text.codeUnitAt(i + 1) : 0;
        bad = next < 0xDC00 || next > 0xDFFF;
        if (!bad) width = 2;
      } else {
        bad = c >= 0xDC00 && c <= 0xDFFF;
      }
      if (bad) {
        (out ??= StringBuffer())
          ..write(text.substring(from, i))
          ..write('\uFFFD');
        from = i + 1;
      } else if (width == 2) {
        i++;
      }
    }
    if (out == null) return text;
    out.write(text.substring(from));
    return out.toString();
  }

  /// true when [text] needs no change of [safeText]
  static bool isSafe(String text) => identical(safeText(text), text);

  String _text(String raw) {
    String text = safeText(raw);
    int room = _left < maxValueBytes ? _left : maxValueBytes;
    String out = cutBytes(text, room < 0 ? 0 : room);
    if (!_countEscapes) {
      _left -= utf8Length(out) + 3;
      return out;
    }
    int size = jsonLength(out);
    while (size > _left && room > 0) {
      // smaller each time: by the share that is too much, at least 1
      room = _left <= 0 ? 0 : (room * _left ~/ size).clamp(0, room - 1);
      out = cutBytes(text, room);
      size = jsonLength(out);
    }
    _left -= size + 3;
    return out;
  }

  Map<String, Object?> _map(Map<Object?, Object?> map, int depth) {
    Map<String, Object?> out = <String, Object?>{};
    _left -= 3; // the brackets and the comma
    int seen = 0;
    for (MapEntry<Object?, Object?> e in map.entries) {
      if (_left <= 0) {
        out['...'] = '${map.length - seen} more fields';
        truncated = true;
        break;
      }
      seen++;
      String key = safeText('${e.key}');
      rawBytes += 2 * key.length + 32;
      _left -= (_countEscapes ? jsonLength(key) : utf8Length(key)) + 4;
      String lower = key.toLowerCase();
      Object? v = e.value;
      String Function(String url)? mask = urlMask;
      if (hiddenFields.contains(lower)) {
        out[key] = hidden;
        _left -= hidden.length + 3;
      } else if (mask != null && v is String && urlKeys.contains(lower)) {
        // a URL: the secrets of its query go, the rest stays as it is
        rawBytes += 2 * v.length;
        out[key] = _text(mask(v));
      } else {
        out[key] = _value(v, depth + 1);
      }
    }
    return out;
  }

  List<Object?> _list(Iterable<Object?> list, int depth) {
    List<Object?> out = <Object?>[];
    _left -= 3; // the brackets and the comma
    int seen = 0;
    for (Object? v in list) {
      if (_left <= 0) {
        out.add('... ${list.length - seen} more items');
        truncated = true;
        break;
      }
      seen++;
      out.add(_value(v, depth + 1));
    }
    return out;
  }

  /// the bytes of [text] in UTF-8, with no copy
  static int utf8Length(String text) {
    int n = 0;
    for (int i = 0; i < text.length; i++) {
      int c = text.codeUnitAt(i);
      if (c < 0x80) {
        n += 1;
      } else if (c < 0x800) {
        n += 2;
      } else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < text.length) {
        n += 4;
        i++;
      } else {
        n += 3;
      }
    }
    return n;
  }

  /// the bytes of [text] in UTF-8 JSON, with no quotes around it
  static int jsonLength(String text) {
    int n = utf8Length(text);
    for (int i = 0; i < text.length; i++) {
      int c = text.codeUnitAt(i);
      if (c == 0x22 || c == 0x5C) {
        n += 1;
      } else if (c < 0x20) {
        // \b \t \n \f \r are two bytes, the others are \u00XX
        bool short = c >= 8 && c <= 13 && c != 11;
        n += short ? 1 : 5;
      }
    }
    return n;
  }

  /// [text] cut to at most [max] UTF-8 bytes, with a note of how much
  /// was cut. Never cuts a surrogate pair in two.
  static String cutBytes(String text, int max) {
    if (text.length * 3 <= max) return text;
    int total = utf8Length(text);
    if (total <= max) return text;
    String note = '... (${total - max} more bytes)';
    int room = max - note.length;
    if (room <= 0) return note;
    int n = 0;
    int end = 0;
    while (end < text.length) {
      int c = text.codeUnitAt(end);
      int size = c < 0x80
          ? 1
          : c < 0x800
          ? 2
          : (c >= 0xD800 && c <= 0xDBFF)
          ? 4
          : 3;
      if (n + size > room) break;
      n += size;
      end += size == 4 ? 2 : 1;
    }
    // a lone high surrogate at the end counts as a pair
    if (end > text.length) end = text.length;
    return '${text.substring(0, end)}... (${total - n} more bytes)';
  }
}
