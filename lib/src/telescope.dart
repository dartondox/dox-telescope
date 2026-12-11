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

  /// the store of the tables, on the connection of the config
  static TelescopeStore get store => TelescopeStore(_config?.connection);

  /// Start the watchers of [config] in this isolate. Nothing happens when
  /// `config.enabled` is false.
  /// [store] is for tests: it replaces the store of the recorder.
  static void start(TelescopeConfig config, {TelescopeStore? store}) {
    stopWatchers();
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
    _recorder = Recorder(config, store ?? TelescopeStore(config.connection));
    _types = <EntryType>{for (Watcher w in config.watchers) w.type};
    // the ORM provider may close the pools before this provider shuts
    // down: write what is left first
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

  /// Stop the watchers and write what is left.
  /// how long [stop] waits for the last write
  static const Duration stopTimeout = Duration(seconds: 5);

  static Future<void> stop() async {
    Recorder? recorder = _recorder;
    stopWatchers();
    _config = null;
    // a hung database must not block the shutdown of the app
    await recorder?.flush().timeout(stopTimeout, onTimeout: () {});
  }

  static void stopWatchers() {
    for (Watcher watcher in _config?.watchers ?? const <Watcher>[]) {
      watcher.stop();
    }
    _recorder?.cancel();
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
    String id = batchId ?? IncomingEntry.newId();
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

  static Future<void> _flushForClose() async =>
      _recorder?.flush().timeout(stopTimeout, onTimeout: () {});

  /// Write the entries in memory now.
  static Future<void> flush() async => _recorder?.flush();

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
      batchId: batch ?? IncomingEntry.newId(),
    );
    if (config.filterBatch == null) {
      // the filter first: an entry it drops is never shaped or encoded
      recorder.tag(entry);
      bool? wanted = recorder.wanted(entry);
      if (wanted == false) return;
      // null: the state is old; the write filters it
      entry.filtered = wanted == true;
    }
    Shaper shaper = Shaper(
      hiddenFields: Telescope._hiddenFields,
      maxValueBytes: config.maxContentBytes,
      maxEntryBytes: config.maxEntryBytes,
    );
    entry.content = shaper.shape(content);
    entry.json = shaper.json;
    entry.size = shaper.used;
    recorder.add(entry);
  } catch (_) {
    // dropped
  }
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
  Uri out = uri.userInfo.isEmpty ? uri : uri.replace(userInfo: '');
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
