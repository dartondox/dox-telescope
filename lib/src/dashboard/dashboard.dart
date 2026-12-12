import 'dart:async';
import 'dart:io' show ContentType, HttpStatus, stderr;

import 'package:dox_core/dox_core.dart';

import '../entry.dart';
import '../search_query.dart';
import '../store.dart';
import '../telescope.dart';
import '../telescope_config.dart';
import 'html.dart';
import 'icons.dart';
import 'trace_view.dart';
import 'views.dart';

/// The router of the dashboard. `TelescopeDashboard.register` adds it.
class TelescopeRouter extends Router {
  TelescopeRouter(this.dashboard);

  final TelescopeDashboard dashboard;

  @override
  void register() => dashboard.routes();
}

/// The routes of the dashboard at `TelescopeConfig.path`. Plain HTML,
/// rendered here; no script, no file from another site.
///
/// Every page checks `TelescopeConfig.authorize` first. A POST (pause,
/// clear, monitoring) also needs an `Origin` (or `Sec-Fetch-Site`) of
/// this same site, so another site can not send it with the cookies of
/// a user. A GET never changes data.
class TelescopeDashboard {
  TelescopeDashboard(this.config);

  final TelescopeConfig config;

  String get base {
    String p = config.path.startsWith('/') ? config.path : '/${config.path}';
    return p.endsWith('/') ? p.substring(0, p.length - 1) : p;
  }

  static const int perPage = 50;

  /// add the routes: a router in the container, so the global
  /// middleware of the app runs on them too (eg. a block or a session).
  /// Call it in `setup()` of a provider.
  void register() {
    Dox().ioc.router<TelescopeRouter>(
      (IocContainer c) => TelescopeRouter(this),
    );
  }

  /// the routes, with `TelescopeConfig.middleware` before each one
  void routes() {
    List<Object> mw = config.middleware;
    String b = base.substring(1);
    Route.get(b, <dynamic>[...mw, home]);
    Route.get('$b/monitoring', <dynamic>[...mw, monitoring]);
    Route.post('$b/monitoring', <dynamic>[...mw, changeMonitoring]);
    Route.post('$b/pause', <dynamic>[...mw, pause]);
    Route.post('$b/clear', <dynamic>[...mw, clear]);
    Route.get('$b/theme/{theme}', <dynamic>[...mw, setTheme]);
    Route.get('$b/{type}', <dynamic>[...mw, list]);
    Route.get('$b/{type}/{uuid}', <dynamic>[...mw, show]);
  }

  TelescopeStore get _store => TelescopeStore(config.connection);

  Future<DoxResponse> home(DoxRequest req) =>
      _guard(req, () async => redirect('$base/requests', status: 303));

  Future<DoxResponse> list(DoxRequest req) => _guard(req, () async {
    EntryType? type = EntryType.fromSlug('${req.param['type']}');
    if (type == null) return _notFound(req);
    String tag = fitTag('${req.input('tag') ?? ''}'.trim());
    // parsed once: the store gets the terms, the page their text
    SearchQuery query = SearchQuery.parse('${req.input('q') ?? ''}');
    String search = query.toString();
    int page = req.integer('page', 1).clamp(1, 100000);
    bool live = req.input('live') == '1';
    bool filtered = tag.isNotEmpty || search.isNotEmpty;
    List<StoredEntry> entries;
    int? total;
    bool failed = false;
    try {
      entries = await _store.list(type, tag: tag, query: query, page: page);
      total = filtered
          ? await _store.count(type, tag: tag, query: query)
          : null;
    } catch (error) {
      // a database error is never a 500 page, and never shown; the log
      // gets it, once a minute at most
      _logFailure(error);
      entries = <StoredEntry>[];
      total = 0;
      failed = true;
    }
    Map<String, int> families = type == EntryType.exception
        ? await _store.familyCounts(<String>[
            for (StoredEntry e in entries) ?e.familyHash,
          ])
        : const <String, int>{};
    String listUrl = req.uri.hasQuery
        ? '${req.uri.path}?${req.uri.query}'
        : req.uri.path;
    Views v = await _views(req, live: live, from: safeLocal(listUrl, base, ''));
    String title = filtered
        ? '<a href="${Html.esc('$base/${type.slug}')}">${Html.esc(type.title)}</a>'
              '<span class="crumb">Search</span>'
        : Html.esc(type.title);
    return _html(
      v.page(
        title: <String>[
          type.title,
          if (search.isNotEmpty) search,
          if (tag.isNotEmpty) tag,
        ].join(': '),
        current: type.slug,
        top: v.top(title, type: type, tag: tag, search: search),
        body: v.list(
          type,
          entries,
          tag: tag,
          search: search,
          total: total,
          failed: failed,
          page: page,
          hasMore: entries.length == perPage,
          families: families,
        ),
        refresh: live ? 5 : 0,
      ),
    );
  });

  Future<DoxResponse> show(DoxRequest req) => _guard(req, () async {
    StoredEntry? entry = await _store.find('${req.param['uuid']}');
    EntryType? type = entry?.type;
    if (entry == null || type == null || type.slug != '${req.param['type']}') {
      return _notFound(req);
    }
    var (List<StoredEntry> batch, int batchTotal) = await _store.batchOf(entry);
    List<String> tags = await _store.tagsOf(entry.uuid);
    String? hash = entry.familyHash;
    int occurrences = 0;
    if (hash != null && type == EntryType.exception) {
      occurrences = (await _store.familyCounts(<String>[hash]))[hash] ?? 0;
    }
    String tl = '${req.input('tl') ?? ''}';
    bool known = TraceExplorer.filters.any(((String, String) f) => f.$1 == tl);
    // the list the user came from: the back link goes there
    String from = safeLocal('${req.input('from') ?? ''}', base, '');
    // only a list of a type: not an entry, the theme or monitoring
    if (_listType(from) == null) from = '';
    Views v = await _views(req, traceFilter: known ? tl : '', from: from);
    String here = '$base/${type.slug}';
    String title =
        '<a class="back" href="${Html.esc(from.isEmpty ? here : from)}" '
        'title="${Html.esc(from.isEmpty ? 'The list of ${type.title.toLowerCase()}' : 'The list you came from')}">'
        '${Icons.back}<span>Back to ${Html.esc((_listType(from) ?? type).title.toLowerCase())}</span></a>'
        '<a href="${Html.esc(here)}">${Html.esc(type.title)}</a>'
        '<span class="crumb">Details</span>';
    return _html(
      v.page(
        title: '${type.title} details',
        current: type.slug,
        top: v.top(title, back: v.here),
        body: v.detail(entry, batch, tags, occurrences, batchTotal: batchTotal),
      ),
    );
  });

  Future<DoxResponse> monitoring(DoxRequest req) => _guard(req, () async {
    var (_, Set<String> tags) = await _store.state();
    Views v = await _views(req);
    return _html(
      v.page(
        title: 'Monitored tags',
        current: 'monitoring',
        top: v.top('Monitored tags', back: '$base/monitoring'),
        body: v.monitoring(tags),
      ),
    );
  });

  Future<DoxResponse> changeMonitoring(DoxRequest req) =>
      _guard(req, post: true, () async {
        String tag = fitTag('${req.input('tag') ?? ''}'.trim());
        if (tag.isNotEmpty && tag != TelescopeStore.pausedTag) {
          if (req.input('action') == 'remove') {
            await _store.unmonitor(tag);
            currentRecorder()?.noteState(unmonitor: tag);
          } else {
            await _store.monitor(tag);
            currentRecorder()?.noteState(monitor: tag);
          }
        }
        return redirect('$base/monitoring', status: 303);
      });

  Future<DoxResponse> pause(DoxRequest req) =>
      _guard(req, post: true, () async {
        bool paused = req.input('paused') == '1';
        await _store.setPaused(paused);
        currentRecorder()?.noteState(paused: paused);
        return redirect(_back(req), status: 303);
      });

  Future<DoxResponse> clear(DoxRequest req) =>
      _guard(req, post: true, () async {
        await _store.clear();
        return redirect('$base/requests', status: 303);
      });

  /// the name of the cookie with the theme
  static const String themeCookie = 'telescope_theme';

  /// [value] if it is a theme, else empty (the system decides)
  static String theme(String? value) =>
      value == 'light' || value == 'dark' ? value! : '';

  /// Set the theme cookie and go back. A theme is no app data and it does
  /// not touch the database, so a GET may set it.
  Future<DoxResponse> setTheme(DoxRequest req) => _guard(req, () async {
    String value = theme('${req.param['theme']}');
    String cookie = value.isEmpty
        ? '$themeCookie=; Max-Age=0'
        : '$themeCookie=$value; Max-Age=31536000';
    return _secure(
      redirect(_back(req), status: 303).header(
        'Set-Cookie',
        '$cookie; Path=$base; SameSite=Lax; HttpOnly'
            '${req.isSecure() ? '; Secure' : ''}',
      ),
    );
  });

  /// back to a dashboard page, never to another site
  String _back(DoxRequest req) =>
      safeLocal('${req.input('back') ?? ''}', base, '$base/requests');

  /// the type of the list at [from] (`<base>/queries?q=...`), or null
  EntryType? _listType(String from) {
    if (from.isEmpty) return null;
    String path = Uri.tryParse(from)?.path ?? '';
    if (!path.startsWith('$base/')) return null;
    List<String> parts = path.substring(base.length).split('/');
    return parts.length == 2 ? EntryType.fromSlug(parts[1]) : null;
  }

  static DateTime? _lastFailureLog;

  /// write [error] to stderr, at most once a minute
  static void _logFailure(Object error) {
    DateTime now = DateTime.now();
    DateTime? last = _lastFailureLog;
    if (last != null && now.difference(last) < const Duration(minutes: 1)) {
      return;
    }
    _lastFailureLog = now;
    stderr.writeln('[telescope] a dashboard list could not be loaded: $error');
  }

  /// the most characters of a `back` or `from` address
  static const int maxLocalLength = 2048;

  /// [to] when it is a page of the dashboard at [base]; else [fallback].
  /// A control character (eg. CR LF) or a character outside ASCII can not
  /// go in a header, and a very long address is not kept.
  static String safeLocal(String to, String base, String fallback) {
    // only printable ASCII: a header takes nothing else (a browser sends
    // other characters percent-encoded)
    // a backslash too: a browser reads `/\\evil.com` as another site
    bool control = to.codeUnits.any(
      (int c) => c < 0x20 || c > 0x7e || c == 0x5c,
    );
    if (!to.startsWith('$base/') ||
        to.startsWith('//') ||
        control ||
        to.length > maxLocalLength) {
      return fallback;
    }
    // the path as a browser reads it (dot segments, `%2E`) must stay in
    // the dashboard too
    Uri? uri = Uri.tryParse(to);
    String path = uri?.path ?? '';
    bool dots = path.split('/').any((String p) => p == '.' || p == '..');
    return uri != null && path.startsWith('$base/') && !dots ? to : fallback;
  }

  /// the views, with the paused state and the menu counts
  Future<Views> _views(
    DoxRequest req, {
    bool live = false,
    String traceFilter = '',
    String from = '',
  }) async {
    var (bool paused, _) = await _store.state();
    return Views(
      base,
      counts: await _store.typeCounts(),
      paused: paused,
      live: live,
      theme: theme(req.cookie(themeCookie, decrypt: false)),
      traceFilter: traceFilter,
      from: from,
      here: req.uri.hasQuery
          ? '${req.uri.path}?${req.uri.query}'
          : req.uri.path,
    );
  }

  /// runs [body] when the user may see the dashboard. Its queries are
  /// not recorded.
  Future<DoxResponse> _guard(
    DoxRequest req,
    Future<DoxResponse> Function() body, {
    bool post = false,
  }) {
    return Telescope.withoutRecording(() async {
      if (!await allowed(req)) {
        return _text('Forbidden', HttpStatus.forbidden);
      }
      if (post && !sameSite(req)) {
        return _text('Forbidden: cross-site request', HttpStatus.forbidden);
      }
      return body();
    });
  }

  /// [TelescopeConfig.authorize], or the local environment when it is
  /// not set
  Future<bool> allowed(DoxRequest req) async {
    TelescopeGate? gate = config.authorize;
    if (gate == null) return TelescopeConfig.isLocal;
    try {
      return await gate(req);
    } catch (_) {
      return false;
    }
  }

  /// true when the browser says the request comes from this site
  static bool sameSite(DoxRequest req) {
    String? origin = req.header('origin');
    if (origin != null && origin != 'null') {
      Uri? uri = Uri.tryParse(origin);
      if (uri != null && uri.hasAuthority && uri.authority == req.host()) {
        return true;
      }
    }
    // behind a proxy that changes `Host`, Origin and Host differ. The
    // browser sets Sec-Fetch-Site itself; a page can not set it.
    return req.header('sec-fetch-site') == 'same-origin';
  }

  DoxResponse _html(String html) =>
      _secure(response(html).contentType(ContentType.html));

  DoxResponse _text(String text, int status) =>
      _secure(response(text).statusCode(status).contentType(ContentType.text));

  DoxResponse _notFound(DoxRequest req) => _text('Not found', 404);

  /// no script runs on the page, and no other site may frame it
  static DoxResponse _secure(DoxResponse res) => res
      .header(
        'Content-Security-Policy',
        "default-src 'none'; style-src 'unsafe-inline'; img-src data:; "
            "frame-src 'self'; form-action 'self'; base-uri 'none'; "
            "frame-ancestors 'none'",
      )
      .header('X-Content-Type-Options', 'nosniff')
      .header('Referrer-Policy', 'no-referrer')
      .header('Cache-Control', 'no-store');
}
