import 'dart:async';
import 'dart:io' show ProcessInfo;

import 'package:dox_convert/dox_convert.dart';
import 'package:dox_core/dox_core.dart';
import 'package:dox_orm/dox_orm.dart' show Model;
import 'package:dox_core/isolate/group_identity.dart';

import '../entry.dart';
import '../replay.dart';
import '../telescope.dart';
import '../watcher.dart';

/// Records each request that matched a route: method, path, route,
/// status, time, headers, input, session, user, answer and memory.
///
/// The global middleware of Telescope (`TelescopeMiddleware`) runs the
/// request in a zone with a new batch id, so the queries, logs and
/// exceptions of the request get its id. The requests to
/// `TelescopeConfig.path` and `ignorePaths` are not recorded, and nothing
/// that runs inside them is.
class RequestWatcher extends Watcher {
  RequestWatcher({this.slowMs = 1000});

  /// a request slower than this gets the tag `slow`
  final int slowMs;

  @override
  EntryType get type => EntryType.request;

  @override
  void start() {}

  @override
  void stop() {}

  static final RegExp _slashes = RegExp('/{2,}');

  /// true when [raw] is the dashboard or an ignored path
  static bool _ignored(String raw) {
    // like the router: `//` is one `/`
    String path = raw.replaceAll(_slashes, '/');
    List<String> paths = <String>[
      Telescope.config?.path ?? '/telescope',
      ...?Telescope.config?.ignorePaths,
    ];
    for (String p in paths) {
      String prefix = (p.startsWith('/') ? p : '/$p').replaceAll(_slashes, '/');
      if (prefix.endsWith('/')) prefix = prefix.substring(0, prefix.length - 1);
      if (path == prefix || path.startsWith('$prefix/')) return true;
    }
    return false;
  }

  /// record [req] and its answer [res]
  void _record(
    DoxRequest req,
    DoxResponse res,
    DateTime start,
    Duration time,
    String batch,
  ) {
    int status = _statusOf(res);
    Object? userId;
    try {
      userId = req.auth?.id();
    } catch (_) {
      // no user id
    }
    Map<String, Object?> session = <String, Object?>{};
    if (req.hasSession) {
      try {
        session = req.session.all() as Map<String, Object?>;
      } catch (_) {
        // a broken session store must not stop the record
      }
    }
    Object? payload;
    try {
      payload = req.all();
    } catch (_) {
      // the body is not valid: only the query can be read
      try {
        payload = req.query;
      } catch (_) {
        // the query is not valid too
      }
    }
    List<String> tags = <String>['status:$status'];
    if (userId != null) tags.add('Auth:$userId');
    if (time.inMilliseconds >= slowMs) tags.add('slow');
    recordContent(
      EntryType.request,
      <String, Object?>{
        'method': req.method,
        'uri': maskUri(req.uri),
        'route': req.route.path,
        'controller_action': req.route.name,
        'status': status,
        'duration': time.inMicroseconds / 1000,
        'ip': req.ip(),
        'user': userId == null ? null : '$userId',
        'headers': hideHeaders(_headers(req)),
        // small, and before the answer: a large answer cuts what is after it
        ReplayNote.key: ReplayNote.of(req),
        'payload': payload,
        'session': session,
        'response_headers': hideHeaders(<String, Object?>{
          for (MapEntry<String, dynamic> e in res.headers.entries)
            e.key.toLowerCase(): '${e.value}',
        }),
        'response': _body(res.getContent()),
        'memory': ProcessInfo.currentRss ~/ (1024 * 1024),
        'isolate': Dox().isolateId,
        'isolate_group': GroupIdentity.current != null,
      },
      tags: tags,
      batchId: batch,
      // the times of the request itself, not of this later record
      at: start.add(time),
    );
  }

  /// the status the client gets. An error object as content is a 500,
  /// like the response handler sends it.
  static int _statusOf(DoxResponse res) {
    int? status = res.status;
    if (status != null) return status;
    Object? content = res.getContent();
    if (content is IHttpException) return content.code;
    if (content is Error || content is Exception) return 500;
    return 200;
  }

  static Map<String, Object?> _headers(DoxRequest req) {
    Map<String, Object?> out = <String, Object?>{};
    req.httpHeaders.forEach((String name, List<String> values) {
      out[name.toLowerCase()] = values.join(', ');
    });
    return out;
  }

  static Object? _body(Object? content) {
    if (content == null) return null;
    // a JSON text is stored as JSON, so its hidden fields are hidden
    if (content is String) return _jsonOrText(content);
    // a map, a list, a model or a list of models: the shaper makes JSON
    // of them, with the hidden fields hidden
    if (content is Map || content is Iterable || content is Model) {
      return content;
    }
    if (content is Stream) return '[stream]';
    if (content is IHttpException) return content.toResponse();
    return Telescope.cut('$content');
  }

  /// A JSON text as JSON, so its hidden fields are hidden. A JSON text
  /// longer than `maxEntryBytes` is not parsed (that would cost the
  /// request) and not stored either: it could hold a secret.
  static Object? _jsonOrText(String text) {
    String t = text.trimLeft();
    if (!t.startsWith('{') && !t.startsWith('[')) return text;
    int max = Telescope.config?.maxEntryBytes ?? 64 * 1024;
    if (text.length > max) return '[json, ${text.length} characters]';
    try {
      return const JsonDecoder().convert(text);
    } catch (_) {
      return '[not json, ${text.length} characters]';
    }
  }
}

/// The global middleware of Telescope. `TelescopeProvider` adds it when
/// Telescope is on. Not for app code.
///
/// The dashboard and the ignored paths run with no recording, with all
/// the middleware after this one. Any other request runs in a batch of
/// its own and is recorded when a [RequestWatcher] is on.
class TelescopeMiddleware implements IDoxNextMiddleware {
  const TelescopeMiddleware();

  @override
  Future<DoxResponse> handle(DoxRequest req, Next next) async {
    if (!Telescope.isOn) return next();
    if (RequestWatcher._ignored(req.uri.path)) {
      return Telescope.withoutRecording(next);
    }
    RequestWatcher? watcher = _watcher();
    String batch = newEntryId();
    // the start of the request, before any other entry of its batch
    DateTime start = DateTime.now().toUtc();
    Stopwatch watch = Stopwatch()..start();
    DoxResponse res;
    try {
      res = await Telescope.runInBatch(next, batchId: batch);
    } catch (_) {
      Telescope.endBatch(batch);
      rethrow;
    }
    Duration time = watch.elapsed;
    // after the answer is on its way: the record (input, answer, the
    // parse of a JSON text) never delays it
    recordLater(() {
      try {
        watcher?._record(req, res, start, time, batch);
      } finally {
        Telescope.endBatch(batch);
      }
    });
    return res;
  }

  static RequestWatcher? _watcher() {
    for (Watcher w in Telescope.config?.watchers ?? const <Watcher>[]) {
      if (w is RequestWatcher) return w;
    }
    return null;
  }
}
