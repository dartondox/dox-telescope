import 'dart:async';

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
    String id = batchId ?? newEntryId();
    _recorder?.openBatch(id);
    return runZoned(body, zoneValues: <Object, Object>{_batchKey: id});
  }

  /// The batch [batchId] is done: its entries may be written.
  static void endBatch(String batchId) => _recorder?.endBatch(batchId);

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

/// Record an entry from a watcher of this package. Not exported: watchers
/// of an app use `Telescope.record` with a `TelescopeEntry`.
void recordContent(
  EntryType type,
  Map<String, Object?> content, {
  List<String>? tags,
  String? familyHash,
  String? batchId,
}) {
  Recorder? recorder = Telescope._recorder;
  TelescopeConfig? config = Telescope._config;
  if (recorder == null ||
      config == null ||
      !Telescope._types.contains(type) ||
      Telescope.isOwnWork) {
    return;
  }
  String? batch = batchId ?? Telescope.currentBatchId;
  // A worker or scheduler process records only inside a job or a task,
  // like the web server only inside a request: its polling queries and
  // its idle Redis calls are not entries.
  if (batch == null && !Dox().isWebServer) return;
  // never throws: a record must not break the request, job or task
  try {
    IncomingEntry entry = IncomingEntry(
      type,
      content,
      tags: <String>[...?tags],
      familyHash: familyHash,
      batchId: batch ?? newEntryId(),
    );
    // the tags first, once: the filters and the batch filter see them
    recorder.tag(entry);
    EntryState state = stateOf(entry);
    if (config.filterBatch == null) {
      // the filter first: an entry it drops is never shaped or encoded
      bool? wanted = recorder.wanted(entry);
      if (wanted == false) return;
      // null: the state is old; the write filters it
      state.filtered = wanted == true;
    }
    Shaper shaper = Shaper(
      hiddenFields: Telescope._hiddenFields,
      maxValueBytes: config.maxContentBytes,
      maxEntryBytes: config.maxEntryBytes,
    );
    shaper.shape(content);
    state.json = shaper.json;
    // A filter still runs on it later: it gets the raw content, as
    // documented, so that stays until the entry is decided. Else only
    // the JSON stays.
    bool keepRaw = !state.filtered;
    state.content = keepRaw ? content : const <String, Object?>{};
    // the memory it keeps, about: the object, its id and tags, the JSON
    // text (UTF-16) and, until it is decided, the raw content
    state.rawSize = keepRaw ? 3 * shaper.used : 0;
    state.size = entryOverhead + 2 * shaper.used + state.rawSize;
    recorder.add(entry);
  } catch (_) {
    // dropped
  }
}

/// the bytes of memory that one entry needs besides its JSON, about
const int entryOverhead = 512;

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

/// the recorder of this isolate, for the dashboard. Not exported.
Recorder? currentRecorder() => Telescope._recorder;

/// [headers] with the values of `hiddenHeaders` hidden. Not exported.
Map<String, Object?> hideHeaders(Map<String, Object?> headers) {
  List<String> names = Telescope._hiddenHeaders;
  return <String, Object?>{
    for (MapEntry<String, Object?> e in headers.entries)
      e.key: names.contains(e.key.toLowerCase()) ? Telescope.hidden : e.value,
  };
}

/// [uri] as text, with the values of hidden fields in its query hidden,
/// and no user info. A key like `user[password]` or `password[]` is
/// hidden when one of its parts is a hidden field. Not exported.
String maskUri(Uri uri) {
  // no user info, no fragment (`#access_token=...` of a redirect)
  Uri out = (uri.userInfo.isEmpty ? uri : uri.replace(userInfo: ''))
      .removeFragment();
  if (!out.hasQuery) return '$out';
  bool any = false;
  String query = out.query
      .split('&')
      .map((String part) {
        int eq = part.indexOf('=');
        String raw = eq < 0 ? part : part.substring(0, eq);
        if (!_hiddenQueryKey(raw)) return part;
        any = true;
        return '$raw=${Telescope.hidden}';
      })
      .join('&');
  return any ? '${out.replace(query: query)}' : '$out';
}

bool _hiddenQueryKey(String raw) {
  String key;
  try {
    key = Uri.decodeQueryComponent(raw);
  } catch (_) {
    // a key that can not be read may be anything: hide its value
    return true;
  }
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
