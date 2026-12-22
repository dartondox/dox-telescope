import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'telescope.dart';

/// A recorded request, ready to be sent again.
///
/// The record is not the whole request: secrets are hidden, long values
/// are cut, files and raw bodies are not stored. A request that can not
/// be made again as it was is refused with an [ArgumentError]: another
/// request would give an answer that misleads.
class RequestReplay {
  RequestReplay._(this.method, this.target, this.headers, this.body);

  /// The request of [content], the content of a `request` entry.
  ///
  /// [headers] replace the recorded ones. [values] are the hidden fields
  /// of the query and the body, by their path (`user.password`). With
  /// [withoutHidden] the hidden values that are not given are left out,
  /// else they are an error.
  factory RequestReplay.of(
    Map<String, Object?> content, {
    Map<String, String> headers = const <String, String>{},
    Map<String, String> values = const <String, String>{},
    bool withoutHidden = false,
  }) {
    Object? method = content['method'];
    Object? uri = content['uri'];
    Object? recorded = content['headers'];
    if (method is! String || uri is! String || recorded is! Map) {
      throw ArgumentError(
        'The entry was too large to record in full, so it can not be replayed.',
      );
    }
    _Filler filler = _Filler(values);
    Map<String, String> sent = <String, String>{};
    for (MapEntry<Object?, Object?> e in recorded.entries) {
      String name = '${e.key}'.toLowerCase();
      if (_ownHeaders.contains(name) || name.startsWith(':')) continue;
      if (headers.containsKey(name)) continue;
      String value = '${e.value}';
      _refuseCut(name, value);
      if (value.contains(Telescope.hidden)) {
        filler.missing.add('--header="$name: <value>"');
        continue;
      }
      sent[name] = value;
    }
    sent.addAll(headers);

    _refuseCut('uri', uri);
    String target = _target(uri);
    int q = target.indexOf('?');
    String query = q < 0 ? '' : target.substring(q + 1);
    List<int>? body = _body(content['payload'], recorded, query, filler);
    if (q >= 0) target = '${target.substring(0, q)}${filler.query(query)}';

    filler.refuseUnused();
    if (filler.missing.isNotEmpty && !withoutHidden) {
      throw ArgumentError(
        'Telescope hides some values of this request. Give them:\n'
        '${filler.missing.map((String m) => '  $m').join('\n')}\n'
        'or send the request without them: --without-hidden',
      );
    }
    return RequestReplay._(method, target, sent, body);
  }

  final String method;

  /// the path and the query
  final String target;
  final Map<String, String> headers;
  final List<int>? body;

  /// headers that the HTTP client makes itself
  static const Set<String> _ownHeaders = <String>{
    'accept-encoding',
    'connection',
    'content-length',
    'expect',
    'keep-alive',
    'proxy-connection',
    'te',
    'trailer',
    'transfer-encoding',
    'upgrade',
  };

  /// the notes that `Shaper` leaves where it cuts
  static final RegExp _cutText = RegExp(
    r'\.\.\. \(\d+ more bytes\)$|^\.\.\. \d+ more items$|^\[too deep\]$',
  );

  static void _refuseCut(String name, Object? value) {
    if (value is String && _cutText.hasMatch(value)) {
      throw ArgumentError(
        'The value of "$name" was too long to record in full, so the '
        'request can not be replayed.',
      );
    }
  }

  /// the path and the query of [uri], which can be absolute
  static String _target(String uri) {
    if (uri.startsWith('/')) return uri;
    int scheme = uri.indexOf('://');
    int path = scheme < 0 ? -1 : uri.indexOf('/', scheme + 3);
    if (path < 0) throw ArgumentError('The path "$uri" can not be replayed.');
    return uri.substring(path);
  }

  /// The body, from the recorded input: the query and the body in one map.
  static List<int>? _body(
    Object? payload,
    Map<Object?, Object?> headers,
    String query,
    _Filler filler,
  ) {
    String type = '${headers['content-type'] ?? ''}'.toLowerCase();
    if (type.contains('form-data')) {
      throw ArgumentError(
        'Telescope does not record files, so a multipart request can not be '
        'replayed.',
      );
    }
    bool json = type.contains('json');
    bool form = type.contains('x-www-form-urlencoded');
    Map<String, Object?> fields = <String, Object?>{};
    if ((json || form) && payload is Map) {
      Map<String, String> inQuery = _Filler.pairs(query);
      for (MapEntry<Object?, Object?> e in payload.entries) {
        String key = '${e.key}';
        // ponytail: a nested field (`a[b]=1`) that is in the query and in
        // the body counts as the one of the query
        if (inQuery.containsKey(key) && inQuery[key] == e.value) continue;
        if (inQuery.keys.any((String k) => k.startsWith('$key['))) continue;
        fields[key] = e.value;
      }
    }
    if (fields.isEmpty) {
      int? length = int.tryParse('${headers['content-length'] ?? ''}');
      if (length == 0 || !_hasBody(headers)) return null;
      // 2 bytes of JSON: an empty object, which many clients send
      if (json && length == 2) return utf8.encode('{}');
      throw ArgumentError(
        'Telescope records only a JSON object or a form as the body. This '
        'request had another body, so it can not be replayed.',
      );
    }
    Object? filled = filler.fill(fields);
    if (json) return utf8.encode(jsonEncode(filled));
    List<String> parts = <String>[];
    _form(parts, '', filled);
    return utf8.encode(parts.join('&'));
  }

  static bool _hasBody(Map<Object?, Object?> headers) =>
      headers['content-length'] != null || headers['transfer-encoding'] != null;

  /// [value] as form fields with bracket keys, as dox_core reads them
  static void _form(List<String> out, String key, Object? value) {
    if (value is Map) {
      for (MapEntry<Object?, Object?> e in value.entries) {
        _form(out, key.isEmpty ? '${e.key}' : '$key[${e.key}]', e.value);
      }
    } else if (value is List) {
      for (int i = 0; i < value.length; i++) {
        _form(out, '$key[$i]', value[i]);
      }
    } else {
      out.add(
        '${Uri.encodeQueryComponent(key)}='
        '${Uri.encodeQueryComponent('${value ?? ''}')}',
      );
    }
  }

  /// Send it to [base] (`http://localhost:3000`). A redirect is an
  /// answer, it is not followed.
  Future<ReplayAnswer> send(
    Uri base, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    String root = '$base';
    if (root.endsWith('/')) root = root.substring(0, root.length - 1);
    HttpClient client = HttpClient()
      ..userAgent = null
      ..findProxy = (Uri _) => 'DIRECT';
    try {
      return await _send(client, Uri.parse('$root$target')).timeout(timeout);
    } finally {
      client.close(force: true);
    }
  }

  Future<ReplayAnswer> _send(HttpClient client, Uri url) async {
    Stopwatch watch = Stopwatch()..start();
    HttpClientRequest req = await client.openUrl(method, url);
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    List<int>? bytes = body;
    if (bytes != null) {
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    HttpClientResponse res = await req.close();
    BytesBuilder out = BytesBuilder(copy: false);
    await for (List<int> chunk in res) {
      out.add(chunk);
    }
    return ReplayAnswer(
      res.statusCode,
      watch.elapsed,
      res.headers.value('location'),
      utf8.decode(out.takeBytes(), allowMalformed: true),
    );
  }
}

/// The answer to a [RequestReplay].
class ReplayAnswer {
  ReplayAnswer(this.status, this.time, this.location, this.text);

  final int status;
  final Duration time;
  final String? location;
  final String text;

  /// the JSON value of [text], or the text when it is not JSON
  Object? get body {
    try {
      return jsonDecode(text);
    } on FormatException {
      return text;
    }
  }
}

/// Puts the given values in the place of the hidden ones.
class _Filler {
  _Filler(this._values);

  final Map<String, String> _values;
  final Set<String> _used = <String>{};

  /// the options that would give the hidden values with no value
  final Set<String> missing = <String>{};

  String? _valueOf(String path) {
    String? value = _values[path];
    value == null ? missing.add('--set="$path=<value>"') : _used.add(path);
    return value;
  }

  /// [value] with its hidden fields filled, or left out
  Object? fill(Object? value, [String path = '']) {
    RequestReplay._refuseCut(path, value);
    if (value is List) {
      return <Object?>[
        for (int i = 0; i < value.length; i++) fill(value[i], '$path.$i'),
      ];
    }
    if (value is! Map) return value;
    Map<String, Object?> out = <String, Object?>{};
    for (MapEntry<Object?, Object?> e in value.entries) {
      String key = '${e.key}';
      String at = path.isEmpty ? key : '$path.$key';
      if (key == '...') RequestReplay._refuseCut(at, '... 1 more items');
      if (e.value != Telescope.hidden) {
        out[key] = fill(e.value, at);
        continue;
      }
      String? given = _valueOf(at);
      if (given != null) out[key] = given;
    }
    return out;
  }

  /// [query] with a `?`, its hidden values filled or left out. The other
  /// parts stay as they are.
  String query(String query) {
    List<String> out = <String>[];
    for (String part in query.split('&')) {
      if (!part.endsWith('=${Telescope.hidden}')) {
        out.add(part);
        continue;
      }
      String raw = part.substring(0, part.indexOf('='));
      // `user[password]` is the path `user.password`
      String path = _decode(raw).replaceAll(']', '').replaceAll('[', '.');
      String? given = _valueOf(path);
      if (given != null) out.add('$raw=${Uri.encodeQueryComponent(given)}');
    }
    return out.isEmpty ? '' : '?${out.join('&')}';
  }

  void refuseUnused() {
    for (String path in _values.keys) {
      if (_used.contains(path)) continue;
      throw ArgumentError(
        'The request has no hidden value "$path". --set gives only the '
        'values that Telescope hides.',
      );
    }
  }

  /// the pairs of [query]; the last value of a key counts
  static Map<String, String> pairs(String query) => <String, String>{
    for (String part in query.split('&'))
      if (part.isNotEmpty)
        _decode(part.split('=').first): part.contains('=')
            ? _decode(part.substring(part.indexOf('=') + 1))
            : '',
  };

  static String _decode(String text) {
    try {
      return Uri.decodeQueryComponent(text);
    } catch (_) {
      return text; // a bad escape
    }
  }
}
