import 'dart:async';
import 'dart:io' show ProcessInfo;

import 'package:dox_core/dox_core.dart';

import '../entry.dart';
import '../telescope.dart';
import '../watcher.dart';

/// Records each request that matched a route: method, path, route,
/// status, time, headers, input, session, user, answer and memory.
///
/// It adds one global middleware. The middleware runs the request in a
/// zone with a new batch id, so the queries, logs and exceptions of the
/// request get its id. The requests to `TelescopeConfig.path` and
/// `ignorePaths` are not recorded.
class RequestWatcher extends Watcher {
  RequestWatcher({this.slowMs = 1000});

  /// a request slower than this gets the tag `slow`
  final int slowMs;

  late final TelescopeMiddleware _middleware = TelescopeMiddleware(this);

  @override
  EntryType get type => EntryType.request;

  @override
  void start() => Dox().addGlobalMiddleware(_middleware);

  /// `Dox` clears the global middleware at each start
  @override
  void stop() {}

  /// true when [path] is the dashboard or an ignored path
  bool ignored(String path) {
    List<String> paths = <String>[
      Telescope.config?.path ?? '/telescope',
      ...?Telescope.config?.ignorePaths,
    ];
    for (String p in paths) {
      String prefix = p.startsWith('/') ? p : '/$p';
      if (prefix.endsWith('/')) prefix = prefix.substring(0, prefix.length - 1);
      if (path == prefix || path.startsWith('$prefix/')) return true;
    }
    return false;
  }

  /// record [req] and its answer [res]
  void record(DoxRequest req, DoxResponse res, Duration time, String batch) {
    int status = statusOf(res);
    Object? userId;
    try {
      userId = req.auth?.id();
    } catch (_) {
      // no user id
    }
    Map<String, Object?> session = <String, Object?>{};
    if (req.hasSession) {
      try {
        session = Telescope.safe(req.session.all()) as Map<String, Object?>;
      } catch (_) {
        // a broken session store must not stop the record
      }
    }
    Object? payload;
    try {
      payload = Telescope.safe(req.all());
    } catch (_) {
      payload = null;
    }
    List<String> tags = <String>['status:$status'];
    if (userId != null) tags.add('Auth:$userId');
    if (time.inMilliseconds >= slowMs) tags.add('slow');
    Telescope.record(
      EntryType.request,
      <String, Object?>{
        'method': req.method,
        'uri': req.uri.toString(),
        'route': req.route.path,
        'controller_action': req.route.name,
        'status': status,
        'duration': time.inMicroseconds / 1000,
        'ip': req.ip(),
        'user': userId == null ? null : '$userId',
        'headers': Telescope.hideHeaders(_headers(req)),
        'payload': payload,
        'session': session,
        'response_headers': Telescope.hideHeaders(<String, Object?>{
          for (MapEntry<String, dynamic> e in res.headers.entries)
            e.key.toLowerCase(): '${e.value}',
        }),
        'response': _body(res.getContent()),
        'memory': ProcessInfo.currentRss ~/ (1024 * 1024),
      },
      tags: tags,
      batchId: batch,
    );
  }

  /// the status the client gets. An error object as content is a 500,
  /// like the response handler sends it.
  static int statusOf(DoxResponse res) {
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
    if (content is String) return Telescope.cut(content);
    if (content is Map || content is List) return Telescope.safe(content);
    if (content is Stream) return '[stream]';
    if (content is IHttpException) return Telescope.safe(content.toResponse());
    return Telescope.cut('$content');
  }
}

/// The global middleware of [RequestWatcher]. Not for app code.
class TelescopeMiddleware implements IDoxNextMiddleware {
  TelescopeMiddleware(this.watcher);

  final RequestWatcher watcher;

  @override
  Future<DoxResponse> handle(DoxRequest req, Next next) async {
    if (!Telescope.isOn || watcher.ignored(req.uri.path)) return next();
    String batch = IncomingEntry.newId();
    Stopwatch watch = Stopwatch()..start();
    DoxResponse res = await Telescope.runInBatch(next, batchId: batch);
    try {
      watcher.record(req, res, watch.elapsed, batch);
    } catch (_) {
      // a record never breaks the request
    }
    return res;
  }
}
