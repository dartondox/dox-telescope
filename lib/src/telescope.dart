import 'dart:async';
import 'dart:typed_data';
import 'dart:math' show min;

import 'package:dox_core/dox_core.dart' show Dox;
import 'package:dox_orm/dox_orm.dart' show SqlQueryBuilder;

import 'entry.dart';
import 'recorder.dart';
import 'shaper.dart';
import 'store.dart';
import 'telescope_config.dart';
import 'watcher.dart';

/// Records what the app does, for the dashboard. One per isolate.
///
/// Most apps use `TelescopeProvider`, which calls [start] and [stop].
class Telescope {
  static TelescopeConfig? _config;
  static Recorder? _recorder;
  static Set<EntryType> _types = <EntryType>{};
  static Set<String> _hiddenFields = <String>{};
  static List<String> _hiddenHeaders = <String>[];

  /// zone key of the batch id of the running request, job or task
  static final Object _batchKey = Object();

  /// zone key of the work of Telescope itself, which is never recorded
  static final Object _ownKey = Object();

  /// the config of [start], or null when Telescope is off
  static TelescopeConfig? get config => _config;

  /// true after [start] with an enabled config
  static bool get isOn => _recorder != null;

  /// Start the watchers of [config] in this isolate. Nothing happens when
  /// `config.enabled` is false.
  static void start(TelescopeConfig config) =>
      _start(config, TelescopeStore(config.connection));

  static void _start(TelescopeConfig config, TelescopeStore store) {
    _stopWatchers();
    if (!config.enabled) {
      _config = null;
      return;
    }
    _config = config;
    _hiddenFields = <String>{
      for (String f in config.hiddenFields) f.toLowerCase(),
    };
    _hiddenHeaders = <String>[
      for (String h in config.hiddenHeaders) h.toLowerCase(),
    ];
    _recorder = Recorder(config, store);
    _types = <EntryType>{for (Watcher w in config.watchers) w.type};
    // the ORM provider may close the pools before this provider shuts
    // down: write what is left first, then write no more
    SqlQueryBuilder.beforeClose(_flushForClose);
    for (Watcher watcher in config.watchers) {
      watcher.start();
    }
  }

  /// Run `boot()` of each watcher. `TelescopeProvider.boot` calls it.
  static void boot() {
    if (_recorder == null) return;
    for (Watcher watcher in _config?.watchers ?? const <Watcher>[]) {
      watcher.boot();
    }
  }

  /// how long [stop] waits for the last records and the last write
  static const Duration stopTimeout = Duration(seconds: 5);

  /// the records that wait for a zero delay timer, eg. a request
  static final Set<Future<void>> _pending = <Future<void>>{};

  /// Stop the watchers and write what is left. It waits at most
  /// [stopTimeout]: a hung database must not block the shutdown.
  static Future<void> stop() async {
    Recorder? recorder = _recorder;
    Future<void> last() async {
      // the records that wait for a timer, eg. the last request
      await Future.wait(List<Future<void>>.of(_pending));
      _stopWatchers(close: false);
      _config = null;
      await recorder?.close();
    }

    await last().timeout(
      stopTimeout,
      onTimeout: () {
        _stopWatchers(close: false);
        _config = null;
        recorder?.abort();
      },
    );
    SqlQueryBuilder.removeBeforeClose(_flushForClose);
  }

  static void _stopWatchers({bool close = true}) {
    for (Watcher watcher in _config?.watchers ?? const <Watcher>[]) {
      watcher.stop();
    }
    if (close) _recorder?.cancel();
    _recorder = null;
    _types = <EntryType>{};
  }

  /// true when [type] has a watcher and Telescope is on
  static bool watches(EntryType type) => _types.contains(type);

  /// Record [entry]. It is kept in memory and written later, never on
  /// the way of the request. It does nothing when Telescope is off, when
  /// no watcher of its type is on, or inside the work of Telescope
  /// itself. [batchId] is the batch of the running request, job or task
  /// when it is not given.
  ///
  /// Hidden fields are hidden and long values are cut, like for the
  /// entries of Telescope itself.
  static void record(TelescopeEntry entry, {String? batchId}) {
    if (!watches(entry.type)) return;
    recordContent(
      entry.type,
      entry.toJson(),
      tags: entry.tags,
      familyHash: entry.familyHash,
      batchId: batchId,
    );
  }

  /// Record [value] on the Dumps page. It is a debug helper: it does
  /// nothing when Telescope is off.
  /// ```
  /// Telescope.dump(order.toJson());
  /// ```
  static void dump(Object? value) {
    if (!watches(EntryType.dump)) return;
    recordContent(EntryType.dump, <String, Object?>{'dump': value});
  }

  /// the batch id of the running request, job or task, or null
  static String? get currentBatchId => Zone.current[_batchKey] as String?;

  /// Run [body] as one batch: the entries it records get [batchId] (a
  /// new id when it is not given). End it with [endBatch]. The watchers
  /// of requests, jobs and tasks call both.
  static R runInBatch<R>(R Function() body, {String? batchId}) {
    // an id longer than its column becomes a hash of it
    String id = batchId == null ? newEntryId() : fitId(batchId);
    _recorder?.openBatch(id);
    return runZoned(body, zoneValues: <Object, Object>{_batchKey: id});
  }

  /// The batch [batchId] is done: its entries may be written.
  static void endBatch(String batchId) => _recorder?.endBatch(fitId(batchId));

  /// true inside [withoutRecording]
  static bool get isOwnWork => Zone.current[_ownKey] == true;

  /// Run [body] with no recording: its queries and logs are not
  /// recorded. Telescope runs its own queries in it.
  static R withoutRecording<R>(R Function() body) {
    return runZoned(body, zoneValues: <Object, Object>{_ownKey: true});
  }

  /// the pools close: write what is left, then write no more (a write
  /// would open a pool again)
  static Future<void> _flushForClose() async {
    Recorder? recorder = _recorder;
    if (recorder == null) return;
    await recorder.close().timeout(stopTimeout, onTimeout: recorder.abort);
  }

  /// Write the entries in memory now. The batches that still run (with
  /// `filterBatch`) stay in memory until they end.
  static Future<void> flush() async => _recorder?.flush(held: false);

  /// what hidden values are stored as
  static const String hidden = Shaper.hidden;

  /// [text] cut to `TelescopeConfig.maxContentBytes` UTF-8 bytes
  static String cut(String text) =>
      Shaper.cutBytes(text, _config?.maxContentBytes ?? 16 * 1024);
}

/// what Telescope stores in place of the values of an encrypted job
const String encrypted = 'encrypted';

/// error texts that can quote secret values, each with the text to store
/// in its place
// ponytail: the last 100 only. An error is recorded right after it is
// thrown, so more is needed only if that many fail in between.
final Map<String, String> _secrets = <String, String>{};

/// From now, no entry gets the text of [error]: [as] is stored in its
/// place. Not exported.
void keepSecret(Object error, [String as = encrypted]) {
  try {
    String text = '$error';
    if (text.isEmpty) return;
    for (String t in <String>{text, Telescope.cut(text)}) {
      _secrets[t] = as;
      if (_secrets.length > 100) _secrets.remove(_secrets.keys.first);
    }
  } catch (_) {
    // an error with no text has nothing to hide
  }
}

/// [value] with the secret texts replaced, also in its maps and lists
Object? _withoutSecrets(Object? value) {
  if (value is String) {
    String text = value;
    for (MapEntry<String, String> s in _secrets.entries) {
      text = text.replaceAll(s.key, s.value);
    }
    return text;
  }
  if (value is Map<String, Object?>) {
    return <String, Object?>{
      for (MapEntry<String, Object?> e in value.entries)
        e.key: _withoutSecrets(e.value),
    };
  }
  if (value is List<Object?> && value is! TypedData) {
    return <Object?>[for (Object? v in value) _withoutSecrets(v)];
  }
  return value;
}

/// Record an entry from a watcher of this package. Not exported: watchers
/// of an app use `Telescope.record` with a `TelescopeEntry`.
void recordContent(
  EntryType type,
  Map<String, Object?> content, {
  List<String>? tags,
  String? familyHash,
  String? batchId,
  DateTime? at,
}) {
  Recorder? recorder = Telescope._recorder;
  TelescopeConfig? config = Telescope._config;
  if (recorder == null ||
      config == null ||
      !Telescope._types.contains(type) ||
      Telescope.isOwnWork) {
    return;
  }
  String? batch = batchId == null ? Telescope.currentBatchId : fitId(batchId);
  // A worker or scheduler process records only inside a job or a task,
  // like the web server only inside a request: its polling queries and
  // its idle Redis calls are not entries.
  if (batch == null && !Dox().isWebServer) return;
  // never throws: a record must not break the request, job or task
  try {
    // the one clock read of the entry: its end (or its time, when it
    // has no duration). A hook that read the clock itself gives [at].
    DateTime now = at ?? DateTime.now().toUtc();
    IncomingEntry entry = IncomingEntry(
      type,
      _secrets.isEmpty
          ? content
          : _withoutSecrets(content) as Map<String, Object?>,
      createdAt: now,
      times: timesOf(type, content, now),
      // a tag gets its stored form once, here: every compare sees it
      tags: <String>[for (String t in tags ?? const <String>[]) fitTag(t)],
      familyHash: familyHash == null ? null : fitId(familyHash),
      batchId: batch ?? newEntryId(),
    );
    if (!prepareEntry(entry, config, recorder)) return;
    recorder.add(entry);
  } catch (_) {
    // dropped
  }
}

/// the content key of the duration (in milliseconds) of [type], for the
/// types that have one. The hook records the entry at the end.
String? durationKey(EntryType type) => switch (type) {
  EntryType.request ||
  EntryType.job ||
  EntryType.schedule ||
  EntryType.httpClient => 'duration',
  EntryType.query || EntryType.redis => 'time',
  _ => null,
};

/// The times of the timeline of an entry: `start_us`, the start in
/// microseconds since the epoch (the end minus the duration, or [end]
/// with no duration), and `duration_us` when [content] has a duration.
/// [content] is not changed.
Map<String, Object?> timesOf(
  EntryType type,
  Map<String, Object?> content,
  DateTime end,
) {
  String? key = durationKey(type);
  Object? ms = key == null ? null : content[key];
  int endUs = end.microsecondsSinceEpoch;
  int? durationUs = ms is num && ms >= 0 && ms.isFinite
      ? (ms * 1000).round()
      : null;
  return <String, Object?>{
    'start_us': durationUs == null ? endUs : endUs - durationUs,
    'duration_us': ?durationUs,
  };
}

/// the bytes of memory that one entry needs besides its JSON, about
const int entryOverhead = 512;

/// Tag, filter (when it can), shape and size [entry] for [recorder].
/// False when the entry is dropped. Not exported; the model test of the
/// recorder uses it too.
///
/// The raw content stays until the entry is decided, so `filter` and
/// `filterBatch` get it: it counts in the size as it is (not as its
/// cut JSON). A raw content over [rawLimit] does not stay: `filter` runs
/// on it now, and `filterBatch` gets the masked and cut content.
bool prepareEntry(
  IncomingEntry entry,
  TelescopeConfig config,
  Recorder recorder,
) {
  // the tags first, once: the filters and the batch filter see them
  recorder.tag(entry);
  EntryState state = stateOf(entry);
  if (config.filterBatch == null) {
    // the filter first: an entry it drops is never shaped or encoded
    bool? wanted = recorder.wanted(entry);
    if (wanted == false) return false;
    // null: the state is old; the write filters it
    state.filtered = wanted == true;
  }
  Map<String, Object?> raw = entry.content;
  Shaper shaper = Shaper(
    hiddenFields: Telescope._hiddenFields,
    maxValueBytes: config.maxContentBytes,
    maxEntryBytes: config.maxEntryBytes,
    urlMask: maskUrlText,
  );
  Map<String, Object?> shaped = shaper.shape(raw);
  state.json = shaper.json;
  state.searchText = shaper.searchText;
  int json = 2 * shaper.used;
  if (state.filtered) {
    state.content = const <String, Object?>{};
    state.rawSize = 0;
  } else if (shaper.truncated || shaper.rawBytes > rawLimit(config)) {
    // too big to keep: the entry filter runs now, on the raw entry; the
    // batch filter later gets the shaped content
    if (!recorder.passes(entry)) return false;
    state.filtered = true;
    state.content = shaped;
    state.rawSize = 3 * shaper.used;
  } else {
    state.content = raw;
    state.rawSize = shaper.rawBytes;
  }
  // the search text stays in memory until the write, too
  state.size =
      entryOverhead + json + state.rawSize + 2 * shaper.searchText.length;
  return true;
}

/// the most raw content an entry keeps until it is decided, about
int rawLimit(TelescopeConfig config) => 4 * config.maxEntryBytes;

/// start with [store], for tests. Not exported.
void startTelescopeWith(TelescopeConfig config, TelescopeStore store) =>
    Telescope._start(config, store);

/// Run [record] in a zero delay timer of the root zone (after the answer
/// is on its way). `Telescope.stop` waits for it. Not exported.
void recordLater(void Function() record) {
  Completer<void> done = Completer<void>();
  Telescope._pending.add(done.future);
  Zone.root.createTimer(Duration.zero, () {
    try {
      record();
    } catch (_) {
      // a record never breaks the app
    } finally {
      Telescope._pending.remove(done.future);
      done.complete();
    }
  });
}

/// Run [body] as a batch whose entries wait until [endHeldBatch], also
/// with no batch filter. Not exported.
R runInHeldBatch<R>(R Function() body, String batchId) {
  Telescope._recorder?.openBatch(batchId, hold: true);
  return runZoned(
    body,
    zoneValues: <Object, Object>{Telescope._batchKey: batchId},
  );
}

/// end a batch of [runInHeldBatch]: keep its entries, or drop them.
/// Not exported.
void endHeldBatch(String batchId, {required bool keep}) {
  Recorder? recorder = Telescope._recorder;
  if (recorder == null) return;
  keep ? recorder.endBatch(batchId) : recorder.discardBatch(batchId);
}

/// the recorder of this isolate, for the dashboard. Not exported.
Recorder? currentRecorder() => Telescope._recorder;

/// [headers] with the values of `hiddenHeaders` hidden. Not exported.
Map<String, Object?> hideHeaders(Map<String, Object?> headers) {
  List<String> names = Telescope._hiddenHeaders;
  return <String, Object?>{
    for (MapEntry<String, Object?> e in headers.entries)
      e.key: _headerValue(e.key.toLowerCase(), e.value, names),
  };
}

/// true when the value of the field [name] is stored as `********`. Not
/// exported.
bool isHiddenField(String name) =>
    Telescope._hiddenFields.contains(name.toLowerCase());

/// the headers whose value is a URL
const Set<String> _urlHeaders = <String>{
  'referer',
  'location',
  'content-location',
  'refresh',
};

Object? _headerValue(String name, Object? value, List<String> hidden) {
  if (hidden.contains(name)) return Telescope.hidden;
  if (!_urlHeaders.contains(name) || value == null) return value;
  // a URL in a header: the secrets of its query and fragment go
  String text = '$value';
  if (name == 'refresh') {
    // `5; url=/next?token=...`, also `5; URL = /next`
    Match? m = RegExp(r'url\s*=\s*', caseSensitive: false).firstMatch(text);
    if (m == null) return text;
    return '${text.substring(0, m.end)}${maskUrlText(text.substring(m.end))}';
  }
  return maskUrlText(text);
}

/// [uri] as text, with the values of hidden fields in its query hidden,
/// and no user info. A key like `user[password]` or `password[]` is
/// hidden when one of its parts is a hidden field. Not exported.
String maskUri(Uri uri) => maskUrlText('$uri');

/// [text] with the secrets of a URL hidden: the user info goes, the
/// fragment goes, and the values of hidden fields in the query are
/// `********`. The rest of the text stays byte for byte; a text with no
/// `?`, `#` or `@` is not changed at all. A text that is not a URL but
/// has one of them is cut there. Not exported.
String maskUrlText(String text) {
  int q = text.indexOf('?');
  int hash = text.indexOf('#');
  int at = text.indexOf('@');
  if (q < 0 && hash < 0 && at < 0) return text;
  // `host\@evil` parses to another host: treat it as not a URL
  bool odd = at >= 0 && text.lastIndexOf(r'\', at) >= 0;
  if (odd || Uri.tryParse(text) == null) return _cutText(text, q, hash, at);
  String out = text;
  // the fragment (`#access_token=...` of a redirect)
  if (hash >= 0) {
    out = out.substring(0, hash);
    if (q > hash) q = -1;
  }
  // the user info of `scheme://user:pass@host` and `//user:pass@host`
  int host = _authorityStart(out);
  if (host >= 0) {
    bool inQuery = q >= 0 && host > q;
    int end = out.length;
    for (String stop in <String>['/', '?']) {
      int i = out.indexOf(stop, host);
      if (i >= 0 && i < end) end = i;
    }
    if (inQuery) {
      // `?next=https://a.com&email=b@c.com`: the URL ends with its field.
      // With a `:` before the `@` it can be a password: hide it all.
      int i = out.indexOf('&', host);
      int at = end > host ? out.lastIndexOf('@', end - 1) : -1;
      if (i >= 0 && i < at && !_colon.hasMatch(out.substring(host, at))) {
        end = i;
      }
    }
    int user = end > host ? out.lastIndexOf('@', end - 1) : -1;
    if (user >= host) {
      // in a query the mark stays: the value is the input of the app
      String mark = inQuery ? '${Telescope.hidden}@' : '';
      out = '${out.substring(0, host)}$mark${out.substring(user + 1)}';
      q = out.indexOf('?');
    }
  }
  if (q < 0) return out;
  return '${out.substring(0, q + 1)}${_maskQuery(out.substring(q + 1))}';
}

/// a `:`, also encoded
final RegExp _colon = RegExp(':|%3a', caseSensitive: false);

/// where the authority starts: after `://`, or after a leading `//`;
/// -1 when there is none
int _authorityStart(String text) {
  int scheme = text.indexOf('://');
  if (scheme >= 0) return scheme + 3;
  return text.startsWith('//') ? 2 : -1;
}

/// A text that is not a URL: cut at the first `?`, `#` or `@`. A cut at
/// `@` goes back to the start of the user info (after `://`, a leading
/// `//`, or the last space before it).
String _cutText(String text, int q, int hash, int at) {
  int cut = <int>[q, hash, at].where((int i) => i >= 0).reduce(min);
  if (cut == at) {
    int host = text.lastIndexOf('://', at);
    if (host >= 0) {
      host += 3;
    } else if (text.startsWith('//')) {
      host = 2;
    } else {
      host = text.lastIndexOf(RegExp(r'\s'), at) + 1;
    }
    // a space between the authority and the @: the user info starts there
    int space = text.lastIndexOf(RegExp(r'\s'), at);
    if (space + 1 > host) host = space + 1;
    cut = host;
  }
  return '${text.substring(0, cut)}${Telescope.hidden}';
}

/// [query] with the values of the hidden fields hidden; the rest stays as
/// it is. A field ends at `&`. A hidden field after a `;` counts too, and
/// all after it up to the `&` is hidden: a `;` can be a part of the secret.
String _maskQuery(String query) =>
    query.split('&').map(_maskQueryField).join('&');

String _maskQueryField(String field) {
  int start = 0;
  for (String part in field.split(';')) {
    int eq = part.indexOf('=');
    String raw = eq < 0 ? part : part.substring(0, eq);
    if (_hiddenQueryKey(raw)) {
      return '${field.substring(0, start)}$raw=${Telescope.hidden}';
    }
    start += part.length + 1;
  }
  return field;
}

bool _hiddenQueryKey(String raw) {
  String key;
  try {
    key = Uri.decodeQueryComponent(raw);
  } catch (_) {
    // a key that can not be read may be anything: hide its value
    return true;
  }
  // `&amp;token=`, `+token=`, ` token=`: the key is still `token`
  key = key.trim();
  if (key.toLowerCase().startsWith('amp;')) key = key.substring(4);
  while (key.startsWith('+')) {
    key = key.substring(1);
  }
  key = key.trim();
  for (String part in key.split(RegExp(r'[\[\]]'))) {
    if (part.isNotEmpty &&
        Telescope._hiddenFields.contains(part.toLowerCase())) {
      return true;
    }
  }
  return false;
}

/// The part of [key] up to the first hidden key prefix, then
/// `********`. Null when [key] has none. Not exported.
String? hiddenKey(String key) {
  for (String prefix
      in Telescope._config?.hiddenKeyPrefixes ?? const <String>[]) {
    int at = key.indexOf(prefix);
    if (at >= 0) {
      return '${key.substring(0, at + prefix.length)}${Telescope.hidden}';
    }
  }
  return null;
}
