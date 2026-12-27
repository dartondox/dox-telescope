import 'dart:convert' show utf8;
import 'dart:convert' as sdk show jsonDecode, jsonEncode;
import 'dart:io';
import 'dart:typed_data';

import 'package:dox_convert/dox_convert.dart' show jsonEncode;
import 'package:dox_core/dox_core.dart' show DoxRequest;
import 'package:dox_core/http/request/http_request_body.dart';

import 'shaper.dart';
import 'telescope.dart';

/// What a record needs so that `dox replay` can make the same request
/// again: the recorded input is the query and the body in one map, and
/// some changes leave no mark in it.
class ReplayNote {
  ReplayNote._();

  /// the field of the entry
  static const String key = Shaper.noSearchKey;

  /// The note of [req], for its entry, as JSON text: the names in it are
  /// no input, so `hiddenFields` must not match them.
  /// - `body`: `json`, `form` or `none`
  /// - `query_only`: the query fields that are not in the body
  /// - `json`: the paths of the hidden body fields that are not text
  /// - `refuse`: why the request can not be made again
  static String of(DoxRequest req) {
    ReplayNote note = ReplayNote._();
    try {
      String kind = note._bodyKind(req);
      if (note._refuse == null) note._lookAtUri(req.uri);
      req.httpHeaders.forEach(note._lookAtHeader);
      req.query.keys.forEach(note._text);
      Map<String, dynamic> body = req.body;
      if (note._refuse == null && kind != 'none') note._look(body, '');
      if (note._refuse == null) {
        List<String> queryOnly = <String>[
          for (String key in req.query.keys)
            if (!body.containsKey(key)) key,
        ];
        String text = jsonEncode(<String, Object?>{
          'body': kind,
          if (queryOnly.isNotEmpty) 'query_only': queryOnly,
          if (note._json.isNotEmpty) 'json': note._json,
        });
        if (text.length <= _maxLength) return text;
        note._refuse = 'it has too many fields to note';
      }
    } catch (_) {
      // the note never stops the record of the request
      note._refuse ??= 'its input could not be read';
    }
    return jsonEncode(<String, Object?>{'refuse': note._refuse});
  }

  /// the most characters of a note: it takes room from the input
  static const int _maxLength = 2048;

  final List<String> _json = <String>[];
  String? _refuse;

  static const String _tooLarge = 'it is too large to record in full';

  /// The bytes that the walk of the body can still see. An input over it
  /// is cut in the entry, so there is no need to read on.
  int _left = Telescope.config?.maxEntryBytes ?? 64 * 1024;

  String _bodyKind(DoxRequest req) {
    RequestBody body = req.requestBody;
    switch (body.kind) {
      case BodyKind.json:
        if (body.json is! Map) _refuse = 'its JSON body is not an object';
        return 'json';
      case BodyKind.urlEncoded:
        String text = body.text ?? '';
        if (text.length > 4 * _left) {
          _refuse = _tooLarge;
        } else if (_repeats(text)) {
          _refuse = 'its form has the same field more than one time';
        }
        return 'form';
      case BodyKind.multipart:
        _refuse = 'it is a multipart request, and files are not recorded';
      case BodyKind.invalidJson:
        _refuse = 'its body is not valid JSON';
      case BodyKind.other:
      case BodyKind.none:
        if (_hasBody(req, body.kind)) {
          _refuse = 'its body is not JSON or a form, and was not recorded';
        }
    }
    return 'none';
  }

  /// true when [req] has, or can have, a body that dox_core did not read
  static bool _hasBody(DoxRequest req, BodyKind kind) {
    int length = req.httpRequest.contentLength;
    if (length >= 0) return length > 0;
    if (req.httpHeaders.value('transfer-encoding') != null) return true;
    // HTTP/2 needs no header for a body: only the kind of request tells
    if (!req.httpRequest.protocolVersion.startsWith('2')) return false;
    if (kind == BodyKind.other) return true;
    return req.httpHeaders.value('content-type') == null &&
        const <String>['POST', 'PUT', 'PATCH'].contains(req.httpRequest.method);
  }

  /// Refuse when the mask changed more of [uri] than values of the query:
  /// `RequestReplay` can fill only these.
  void _lookAtUri(Uri uri) {
    String text = '$uri';
    // twice, like the record: the watcher masks it, and then the shaper
    String masked = maskUrlText(maskUri(uri));
    if (masked == text) return;
    List<String> before = text.split('&');
    List<String> after = masked.split('&');
    bool same = before.length == after.length;
    for (int i = 0; same && i < before.length; i++) {
      if (before[i] == after[i]) continue;
      // the first part has the path; its value is after the `?`
      int from = i == 0 ? text.indexOf('?') : 0;
      int eq = from < 0 ? -1 : before[i].indexOf('=', from);
      // `?token` is `?token=` for the app
      String name = eq < 0 ? '${before[i]}=' : before[i].substring(0, eq + 1);
      same =
          from >= 0 &&
          after[i].startsWith(name) &&
          after[i].contains(Telescope.hidden, name.length);
    }
    if (!same) _refuse = 'a part of its URL is not recorded';
  }

  /// refuse when the record changes a header (a URL in it) with no mark
  void _lookAtHeader(String name, List<String> values) {
    String key = name.toLowerCase();
    String value = values.join(', ');
    String kept = '${hideHeaders(<String, Object?>{key: value})[key]}';
    if (Shaper.urlKeys.contains(key)) kept = maskUrlText(kept);
    if (kept != value && !kept.contains(Telescope.hidden)) {
      _refuse ??= 'a part of its header "$key" is not recorded';
    }
  }

  /// true when a field with no brackets is in the form [text] twice:
  /// `req.body` has only its last value
  static bool _repeats(String text) {
    Set<String> seen = <String>{};
    for (String part in text.split('&')) {
      if (part.isEmpty) continue;
      String key = _Filler._decode(part.split('=').first);
      if (!key.contains('[') && !seen.add(key)) return true;
    }
    return false;
  }

  /// find what the shaper changes with no mark, or hides
  void _look(Object? value, String path) {
    if (_refuse != null) return;
    _left -= 2 + (value is String ? value.length : 0);
    if (_left < 0) {
      _refuse = _tooLarge;
    } else if (value is String) {
      _text(value);
    } else if (value is double) {
      if (!value.isFinite) _refuse = 'a number in it is too large for JSON';
    } else if (value is List) {
      for (int i = 0; i < value.length && _refuse == null; i++) {
        _look(value[i], '$path.$i');
      }
    } else if (value is Map) {
      for (MapEntry<Object?, Object?> e in value.entries) {
        if (_refuse != null) return;
        _field('${e.key}', e.value, path);
      }
    }
  }

  void _field(String key, Object? value, String path) {
    _left -= key.length;
    _text(key);
    String at = path.isEmpty ? key : '$path.$key';
    if (isHiddenField(key)) {
      _left -= 2;
      if (value is! String) _json.add(at);
      return;
    }
    if (value is String && Shaper.urlKeys.contains(key.toLowerCase())) {
      String masked = maskUrlText(value);
      if (masked != value && !masked.contains(Telescope.hidden)) {
        _refuse ??= 'a part of the URL in "$at" is not recorded';
      }
    }
    _look(value, at);
  }

  void _text(String text) {
    if (!Shaper.isSafe(text)) {
      _refuse ??= 'a text in it has a character that can not be stored';
    }
  }
}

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
    Map<String, dynamic>? note;
    try {
      note =
          sdk.jsonDecode('${content[ReplayNote.key]}') as Map<String, dynamic>?;
    } catch (_) {
      // cut, or hidden
    }
    if (note == null) {
      throw ArgumentError(
        'The entry does not have all that a replay needs. It was too large, '
        'or an older version of dox_telescope recorded it. Send the request '
        'one time to record it again.',
      );
    }
    if (note['refuse'] != null) {
      throw ArgumentError(
        'The request can not be replayed: ${note['refuse']}.',
      );
    }
    _Filler filler = _Filler(values, _texts(note['json']));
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
    List<int>? body = _body(content['payload'], note, filler);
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

  static Set<String> _texts(Object? list) {
    Set<String> out = <String>{};
    for (Object? v in list is List ? list : const <Object?>[]) {
      _refuseCut('replay', v);
      out.add('$v');
    }
    return out;
  }

  /// The body, from the recorded input: the query and the body in one map.
  static List<int>? _body(
    Object? payload,
    Map<Object?, Object?> note,
    _Filler filler,
  ) {
    Object? kind = note['body'];
    if (kind == 'none') return null;
    if (kind != 'json' && kind != 'form') {
      throw ArgumentError('A newer dox_telescope recorded this request.');
    }
    if (payload is! Map) {
      throw ArgumentError('The body was not recorded, so it can not be sent.');
    }
    Set<String> queryOnly = _texts(note['query_only']);
    Object? filled = filler.fill(<String, Object?>{
      for (MapEntry<Object?, Object?> e in payload.entries)
        if (!queryOnly.contains('${e.key}')) '${e.key}': e.value,
    });
    if (kind == 'json') return utf8.encode(sdk.jsonEncode(filled));
    List<String> parts = <String>[];
    _form(parts, '', filled);
    return utf8.encode(parts.join('&'));
  }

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
      return sdk.jsonDecode(text);
    } on FormatException {
      return text;
    }
  }
}

/// Puts the given values in the place of the hidden ones.
class _Filler {
  _Filler(this._values, this._json);

  final Map<String, String> _values;

  /// the paths of the body values that were not text
  final Set<String> _json;
  final Set<String> _used = <String>{};

  /// the paths of the hidden values so far
  final Set<String> _seen = <String>{};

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
      Object? v = e.value;
      // also a URL with a hidden part
      if (v is! String || !v.contains(Telescope.hidden)) {
        out[key] = fill(v, at);
        continue;
      }
      if (!_seen.add(at)) {
        throw ArgumentError('Two hidden fields have the path "$at".');
      }
      String? given = _valueOf(at);
      if (given != null) {
        out[key] = _json.contains(at) ? _parse(at, given) : given;
      }
    }
    return out;
  }

  static Object? _parse(String path, String text) {
    try {
      return sdk.jsonDecode(text);
    } on FormatException {
      throw ArgumentError(
        'The recorded value of "$path" was not a text. Give --set a JSON '
        'value, for example 123, true, null or "text" with its quotes.',
      );
    }
  }

  /// [query] with a `?`, its hidden values filled or left out. The other
  /// fields stay as they are. A value that is hidden in part is given as
  /// a whole.
  String query(String query) {
    List<String> out = <String>[];
    for (String field in query.split('&')) {
      int eq = field.indexOf('=');
      if (eq < 0 || !field.contains(Telescope.hidden, eq)) {
        out.add(field);
        continue;
      }
      String raw = field.substring(0, eq);
      // `user[password]` is the path `user.password`
      String path = _decode(raw)
          .replaceAll(']', '')
          .replaceAll('[', '.')
          .replaceFirst(RegExp(r'\.$'), '');
      // the body, or the same key before it, had its own value
      String at = path;
      for (int n = 0; !_seen.add(at); n++) {
        at = n == 0 ? 'query.$path' : 'query.$path.$n';
      }
      String? given = _valueOf(at);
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

  static String _decode(String text) {
    try {
      return Uri.decodeQueryComponent(text);
    } catch (_) {
      return text; // a bad escape
    }
  }
}
