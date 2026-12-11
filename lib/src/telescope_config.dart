import 'dart:async';

import 'package:dox_core/dox_core.dart';

import 'entry.dart';
import 'watcher.dart';
import 'watchers/core_watchers.dart';

/// Says if the dashboard may open for [req]. See
/// [TelescopeConfig.authorize].
typedef TelescopeGate = FutureOr<bool> Function(DoxRequest req);

/// Says if an entry is stored. See [TelescopeConfig.filter].
typedef EntryFilter = bool Function(IncomingEntry entry);

/// Says if the entries of one request, job or command are stored. See
/// [TelescopeConfig.filterBatch].
typedef BatchFilter = bool Function(List<IncomingEntry> entries);

/// Gives more tags for an entry. See [TelescopeConfig.tag].
typedef EntryTagger = List<String> Function(IncomingEntry entry);

/// The settings of dox_telescope.
/// ```
/// TelescopeConfig(
///   connection: 'telescope',
///   authorize: (DoxRequest req) => req.auth?.id() == 1,
/// )
/// ```
class TelescopeConfig {
  TelescopeConfig({
    bool? enabled,
    this.connection,
    this.path = '/telescope',
    this.pruneHours = 24,
    this.maxEntries = 100000,
    List<Watcher>? watchers,
    this.ignorePaths = const <String>[],
    this.hiddenHeaders = defaultHiddenHeaders,
    this.hiddenFields = defaultHiddenFields,
    this.hiddenKeyPrefixes = defaultHiddenKeyPrefixes,
    this.maxContentBytes = 16 * 1024,
    this.maxEntryBytes = 64 * 1024,
    this.maxBufferBytes = 16 * 1024 * 1024,
    this.authorize,
    this.middleware = const <Object>[],
    EntryFilter? filter,
    this.filterBatch,
    this.tag,
    this.flushInterval = const Duration(seconds: 1),
  }) : enabled = enabled ?? isLocal,
       watchers = watchers ?? defaultWatchers(),
       filter = filter ?? (isLocal ? null : onlyProblems);

  /// Records only when it is true. Default: on when `APP_ENV` is
  /// `development`, `local`, `test` or `testing`, else off. When it is
  /// off, Telescope adds nothing to the app: no middleware, no listener.
  final bool enabled;

  /// The dox_orm connection of the tables. null is the default
  /// connection.
  final String? connection;

  /// the path of the dashboard
  final String path;

  /// Entries older than this many hours are removed. 0 keeps them.
  final int pruneHours;

  /// At most this many entries are kept. The oldest go first. 0 keeps
  /// all of them.
  final int maxEntries;

  /// What Telescope records. Leave a watcher out to turn it off. Give
  /// options to a watcher with its constructor:
  /// ```
  /// watchers: <Watcher>[RequestWatcher(), QueryWatcher(slowMs: 50)],
  /// ```
  final List<Watcher> watchers;

  /// requests to these paths (and the paths under them) are not
  /// recorded. The dashboard is never recorded.
  final List<String> ignorePaths;

  /// Headers whose values are stored as `********`. Any case.
  final List<String> hiddenHeaders;

  /// Body, query, session and data fields whose values are stored as
  /// `********`, at any depth. Any case.
  final List<String> hiddenFields;

  /// Cache and Redis keys that have one of these parts (eg. the
  /// sessions of the `cache` session driver) are stored as the part and
  /// `********`, and their values are never stored.
  final List<String> hiddenKeyPrefixes;

  /// One text value (a body, a response, SQL) longer than this many
  /// UTF-8 bytes is cut.
  final int maxContentBytes;

  /// The JSON of one entry is at most this many UTF-8 bytes. The fields
  /// past it are left out.
  final int maxEntryBytes;

  /// At most this many bytes of entries wait in memory in each isolate.
  /// Newer entries are dropped until the next write.
  final int maxBufferBytes;

  /// Says who may open the dashboard. Without it the dashboard opens
  /// only when `APP_ENV` is `development`, `local`, `test` or `testing`.
  final TelescopeGate? authorize;

  /// Middleware of the dashboard routes, eg. `AuthMiddleware()` so that
  /// [authorize] can read `req.auth`.
  final List<Object> middleware;

  /// Says if an entry is stored. Default: every entry, but in other
  /// environments than the local ones only problems ([onlyProblems]).
  /// An entry with a monitored tag is always stored.
  final EntryFilter? filter;

  /// Says if the entries of one request, job or task are stored. It runs
  /// after [filter], on the entries that passed it. An entry with a
  /// monitored tag is stored also when it says no.
  ///
  /// For an entry with a large raw content (over 4 × [maxEntryBytes] in
  /// memory) it gets the shaped entry: secrets hidden, long values cut.
  /// [filter] and [tag] still get the raw entry, when it is recorded.
  ///
  /// It runs on a part of a batch. Usually the part is the whole batch:
  /// the entries wait in memory until the request, job or task ends.
  /// When the batch is older than one minute, or the buffer is full, the
  /// part that it has then is decided early, and the next entries of the
  /// batch make the next part. Each part is decided on its own, with the
  /// entries that it has. An entry that is not in a running batch (eg.
  /// the `processed` entry of a job, after its run) is a part of its own.
  final BatchFilter? filterBatch;

  /// more tags for an entry
  final EntryTagger? tag;

  /// how long entries wait in memory before they are written
  final Duration flushInterval;

  /// true when `APP_ENV` is `development`, `local`, `test` or `testing`
  static bool get isLocal => const <String>[
    'development',
    'local',
    'test',
    'testing',
  ].contains(Env.appEnv);

  /// keeps exceptions, failed jobs, slow queries and 5xx answers
  static bool onlyProblems(IncomingEntry entry) => entry.isProblem;

  static const List<String> defaultHiddenHeaders = <String>[
    'authorization',
    'proxy-authorization',
    'cookie',
    'set-cookie',
    'x-csrf-token',
    'x-xsrf-token',
    'x-api-key',
  ];

  /// the sessions of the `cache` session driver, the counters of
  /// `RateLimit` and the login throttle of dox_auth
  static const List<String> defaultHiddenKeyPrefixes = <String>[
    'session:',
    'rate_limit:',
    'auth:throttle:',
  ];

  static const List<String> defaultHiddenFields = <String>[
    'password',
    'password_confirmation',
    'current_password',
    'token',
    'access_token',
    'refresh_token',
    'secret',
    'client_secret',
    'api_key',
    '_token',
    'csrf_token',
  ];
}
