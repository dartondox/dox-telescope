import 'dart:async';
import 'dart:convert';

import 'package:dox_core/dox_core.dart' show Dox;

import 'entry.dart';
import 'recorder.dart';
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

  /// zone key of the batch id of the running request, job or command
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
  static void start(TelescopeConfig config) {
    stopWatchers();
    if (!config.enabled) {
      _config = null;
      return;
    }
    _config = config;
    _recorder = Recorder(config, TelescopeStore(config.connection));
    _types = <EntryType>{for (Watcher w in config.watchers) w.type};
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
  static Future<void> stop() async {
    Recorder? recorder = _recorder;
    stopWatchers();
    _config = null;
    await recorder?.flush();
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

  /// Record an entry. It is kept in memory and written later, never on
  /// the way of the request. It does nothing when Telescope is off, when
  /// no watcher of [type] is on, or inside the work of Telescope itself.
  /// [batchId] is the batch of the running request, job or command when
  /// it is not given.
  static void record(
    EntryType type,
    Map<String, Object?> content, {
    List<String>? tags,
    String? familyHash,
    String? batchId,
  }) {
    Recorder? recorder = _recorder;
    if (recorder == null || !_types.contains(type) || isOwnWork) return;
    String? batch = batchId ?? currentBatchId;
    // A worker or scheduler process records only inside a job or a task,
    // like the web server only inside a request: its polling queries and
    // its idle Redis calls are not entries.
    if (batch == null && !Dox().isWebServer) return;
    recorder.add(
      IncomingEntry(
        type,
        content,
        tags: tags,
        familyHash: familyHash,
        batchId: batch ?? IncomingEntry.newId(),
      ),
    );
  }

  /// Record [value] on the Dumps page. It is a debug helper: it does
  /// nothing when Telescope is off.
  /// ```
  /// Telescope.dump(order.toJson());
  /// ```
  static void dump(Object? value) {
    if (!watches(EntryType.dump)) return;
    record(EntryType.dump, <String, Object?>{'dump': safe(value)});
  }

  /// the batch id of the running request, job or command, or null
  static String? get currentBatchId => Zone.current[_batchKey] as String?;

  /// Run [body] as one batch: the entries it records get [batchId] (a
  /// new id when it is not given). The watchers of requests, jobs and
  /// commands call it.
  static R runInBatch<R>(R Function() body, {String? batchId}) {
    return runZoned(
      body,
      zoneValues: <Object, Object>{_batchKey: batchId ?? IncomingEntry.newId()},
    );
  }

  /// true inside [withoutRecording]
  static bool get isOwnWork => Zone.current[_ownKey] == true;

  /// Run [body] with no recording: its queries and logs are not
  /// recorded. Telescope runs its own queries in it.
  static R withoutRecording<R>(R Function() body) {
    return runZoned(body, zoneValues: <Object, Object>{_ownKey: true});
  }

  /// Write the entries in memory now.
  static Future<void> flush() async => _recorder?.flush();

  // ---- helpers for watchers ----

  static const String hidden = '********';

  /// [headers] with the values of `hiddenHeaders` hidden
  static Map<String, Object?> hideHeaders(Map<String, Object?> headers) {
    List<String> names = _config?.hiddenHeaders ?? const <String>[];
    return <String, Object?>{
      for (MapEntry<String, Object?> e in headers.entries)
        e.key: _has(names, e.key) ? hidden : safe(e.value),
    };
  }

  /// [value] made safe to store: JSON values only, the fields of
  /// `hiddenFields` hidden at any depth, long text cut
  static Object? safe(Object? value, [int depth = 0]) {
    if (value == null || value is num || value is bool) return value;
    if (value is String) return cut(value);
    if (depth > 8) return '[too deep]';
    if (value is Map) {
      List<String> names = _config?.hiddenFields ?? const <String>[];
      return <String, Object?>{
        for (MapEntry<Object?, Object?> e in value.entries)
          '${e.key}': _has(names, '${e.key}')
              ? hidden
              : safe(e.value, depth + 1),
      };
    }
    if (value is Iterable) {
      return <Object?>[for (Object? v in value.take(100)) safe(v, depth + 1)];
    }
    if (value is DateTime) return value.toIso8601String();
    return cut('$value');
  }

  /// [text] cut to `maxContentBytes`
  static String cut(String text) {
    int max = _config?.maxContentBytes ?? 16 * 1024;
    if (text.length <= max) return text;
    return '${text.substring(0, max)}... (${text.length - max} more)';
  }

  /// [value] as JSON text, cut. For a body that is a map or a list.
  static String jsonText(Object? value) {
    try {
      return cut(const JsonEncoder().convert(safe(value)));
    } catch (_) {
      return cut('$value');
    }
  }

  static bool _has(List<String> names, String key) {
    String k = key.toLowerCase();
    for (String name in names) {
      if (name.toLowerCase() == k) return true;
    }
    return false;
  }
}
