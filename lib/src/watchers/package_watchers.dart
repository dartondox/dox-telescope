import 'package:dox_auth/dox_auth.dart' show Gate, GateResponse;
import 'package:dox_cache/dox_cache.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_inertia/dox_inertia.dart'
    show Inertia, InertiaRenderListener;
import 'package:dox_mailer/dox_mailer.dart'
    show
        Address,
        Mail,
        Notification,
        NotificationChannel,
        NotificationListener,
        SentMessage;
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_scheduler/dox_scheduler.dart';
import 'package:dox_view/dox_view.dart';
import 'package:ioredis/ioredis.dart';

import '../entry.dart';
import '../telescope.dart';
import '../watcher.dart';
import 'core_watchers.dart';

/// the key of [model], or null
Object? _keyOf(Object? model) => model is Model ? model.tempIdValue : null;

// The hooks with one slot (`Scheduler.around` and the listeners of the
// notifications, Redis, the HTTP client, the views and Inertia) get the
// wrapper of Telescope once per isolate. It stays when Telescope stops
// and checks `Telescope.watches`, and it always calls the function that
// was there before. So a tool that wraps it after Telescope keeps
// working, and nothing is recorded twice after a restart. A new wrapper
// is put in only when the slot was emptied (null).

/// Records each check of the `Gate` of dox_auth: ability, result and
/// user. Uses `Gate.after`; [stop] removes the hook.
class GateWatcher extends Watcher {
  @override
  EntryType get type => EntryType.gate;

  @override
  void start() {
    Gate.removeAfter<Object?>(_onCheck);
    Gate.after<Object?>(_onCheck);
  }

  @override
  void stop() => Gate.removeAfter<Object?>(_onCheck);

  static void _onCheck(Object? user, String ability, GateResponse res) {
    if (!Telescope.watches(EntryType.gate)) return;
    Object? id = _keyOf(user);
    String result = res.allowed ? 'allowed' : 'denied';
    recordContent(
      EntryType.gate,
      <String, Object?>{
        'summary': '$ability: $result',
        'ability': ability,
        'result': result,
        'user': id?.toString(),
        'message': res.message,
      },
      tags: <String>[result, if (id != null) 'Auth:$id'],
    );
  }
}

/// Records each email that dox_mailer sent: to, subject and the HTML.
/// The dashboard shows the HTML in a sandboxed frame. Uses
/// `Mail.onSent`. The hook is added in `start()` and again in `boot()`,
/// because a mail provider may run `Mail.clearHooks()` in its own
/// `setup()`. A process with no `boot()` (the scheduler) keeps the one of
/// `start()`. Each sent email is recorded once, also when the hook is
/// there twice.
class MailWatcher extends Watcher {
  @override
  EntryType get type => EntryType.mail;

  /// the emails that are recorded already
  static final Expando<bool> _seen = Expando<bool>('telescope mail');

  @override
  void start() => Mail.onSent(_onSent);

  @override
  void boot() => Mail.onSent(_onSent);

  // ponytail: Mail has no way to remove one hook; it stays and checks
  // Telescope.watches
  @override
  void stop() {}

  static void _onSent(SentMessage sent) {
    if (!Telescope.watches(EntryType.mail) || _seen[sent] == true) return;
    _seen[sent] = true;
    String list(List<Address> a) => a.map(_address).join(', ');
    recordContent(
      EntryType.mail,
      <String, Object?>{
        'summary': sent.message.subject,
        'subject': sent.message.subject,
        'from': sent.message.from == null ? null : _address(sent.message.from!),
        'to': list(sent.message.to),
        'cc': list(sent.message.cc),
        'bcc': list(sent.message.bcc),
        'message_id': sent.messageId,
        'text': sent.message.text,
        'html': sent.message.html,
      },
      tags: <String>[for (Address a in sent.message.to) a.email],
    );
  }

  static String _address(Address a) =>
      a.name == null ? a.email : '${a.name} <${a.email}>';
}

/// Records each notification of dox_mailer, per channel. Uses
/// `Notification.sentListener`, and still calls the listener that was
/// there.
class NotificationWatcher extends Watcher {
  @override
  EntryType get type => EntryType.notification;

  static bool _put = false;

  @override
  void start() {
    if (_put && Notification.sentListener != null) return;
    _put = true;
    NotificationListener? previous = Notification.sentListener;
    Notification.sentListener =
        (Object who, Notification n, NotificationChannel c, Object? error) {
          previous?.call(who, n, c, error);
          if (Telescope.watches(EntryType.notification)) {
            _onSent(who, n, c, error);
          }
        };
  }

  @override
  void stop() {}

  static void _onSent(
    Object notifiable,
    Notification notification,
    NotificationChannel channel,
    Object? error,
  ) {
    Object? id = _keyOf(notifiable);
    recordContent(
      EntryType.notification,
      <String, Object?>{
        'summary': '${notification.runtimeType} via ${channel.runtimeType}',
        'notification': '${notification.runtimeType}',
        'channel': '${channel.runtimeType}',
        'notifiable': id == null
            ? '${notifiable.runtimeType}'
            : '${notifiable.runtimeType}:$id',
        'queued': notification.shouldQueue,
        'error': error == null ? null : Telescope.cut('$error'),
      },
      tags: <String>[if (error != null) 'failed'],
    );
  }
}

/// Records each run of a task of dox_scheduler: name, expression,
/// outcome, time and error. Each run is a batch, so its queries and logs
/// show on its page. Uses `Scheduler.around`; an `around` that was there
/// runs inside the one of Telescope.
class ScheduleWatcher extends Watcher {
  /// With [recordSkipped], a run that a filter or a lock skipped
  /// (`when`, `skip`, `environments`, `onOneServer`, an overlap lock) is
  /// recorded too, with the tag `skipped`. Off by default: with
  /// `onOneServer` on many servers, each tick skips on all but one.
  ScheduleWatcher({this.recordSkipped = false});

  final bool recordSkipped;

  /// [recordSkipped] of the started watcher
  static bool _recordSkipped = false;

  @override
  EntryType get type => EntryType.schedule;

  static bool _put = false;

  @override
  void start() {
    _recordSkipped = recordSkipped;
    if (_put && Scheduler.around != null) return;
    _put = true;
    TaskAround? previous = Scheduler.around;
    Scheduler.around = (ScheduledTask task, TaskRun run) =>
        _around(task, previous == null ? run : () => previous(task, run));
  }

  @override
  void stop() {}

  /// the error of each failed run, by batch
  static final Map<String, String> _errors = <String, String>{};

  /// the tasks that have the failure hook of Telescope
  static final Expando<bool> _hooked = Expando<bool>('telescope task');

  static Future<TaskOutcome> _around(ScheduledTask task, TaskRun run) async {
    if (!Telescope.watches(EntryType.schedule)) return run();
    if (_hooked[task] != true) {
      _hooked[task] = true;
      task.failureHooks.add(_failed);
    }
    String batch = newEntryId();
    Stopwatch watch = Stopwatch()..start();
    TaskOutcome? outcome;
    try {
      // held, also with no batch filter: a skipped run drops its entries
      TaskOutcome result = await runInHeldBatch(run, batch);
      outcome = result;
      return result;
    } finally {
      // also when a chained around threw: the batch always ends
      String? error = _errors.remove(batch);
      bool skipped = outcome == TaskOutcome.skipped;
      if (!skipped || _recordSkipped) {
        // failed: the outcome failed, or an around threw (no outcome)
        bool failed = outcome == null || outcome == TaskOutcome.failed;
        recordContent(
          EntryType.schedule,
          <String, Object?>{
            'name': task.name,
            'expression': task.expression.expression,
            'outcome': outcome?.name ?? TaskOutcome.failed.name,
            'duration': watch.elapsedMicroseconds / 1000,
            'error': error,
          },
          tags: <String>[if (failed) 'failed', if (skipped) 'skipped'],
          batchId: batch,
        );
      }
      // a skipped run (eg. the lock of onOneServer): none of its entries
      endHeldBatch(batch, keep: !skipped || _recordSkipped);
    }
  }

  /// the failure hook: it runs in the batch of the run
  static void _failed(Object error, StackTrace stack) {
    String? batch = Telescope.currentBatchId;
    if (batch == null) return;
    _errors[batch] = Telescope.cut('$error');
    recordException(error, stack);
  }
}

/// Records the cache calls of dox_cache: hit, missed, set, forget and
/// flush, with the key and the value. Uses `CacheStore.listen`.
class CacheWatcher extends Watcher {
  @override
  EntryType get type => EntryType.cache;

  @override
  void start() => CacheStore.listen(_onCache);

  @override
  void stop() => CacheStore.removeListener(_onCache);

  static void _onCache(CacheEvent e) {
    if (Telescope.isOwnWork) return;
    // a session, a rate limit counter, a login throttle: no id, no value
    String? masked = hiddenKey(e.key);
    String key = masked ?? e.key;
    recordContent(
      EntryType.cache,
      <String, Object?>{
        'summary': '${e.action.name} $key',
        'type': e.action.name,
        'key': key,
        'value': masked == null ? e.value : null,
        'expiration': e.ttl?.inSeconds,
      },
      tags: <String>[e.action.name],
    );
  }
}

/// Records the writes of dox_orm models: created, updated, deleted,
/// restored and force deleted, with the key and the changes. Uses
/// `Model.listenEvents`.
class ModelWatcher extends Watcher {
  @override
  EntryType get type => EntryType.model;

  @override
  void start() => Model.listenEvents(recordModelEvent);

  @override
  void stop() => Model.removeEventListener(recordModelEvent);
}

const Set<ModelEvent> _keptModelEvents = <ModelEvent>{
  ModelEvent.created,
  ModelEvent.updated,
  ModelEvent.deleted,
  ModelEvent.restored,
  ModelEvent.forceDeleted,
};

/// record [event] of [model]. Not exported.
void recordModelEvent(ModelEvent event, Model<dynamic> model) {
  if (!_keptModelEvents.contains(event) || Telescope.isOwnWork) return;
  String name = '${model.runtimeType}';
  Object? key = model.tempIdValue;
  recordContent(
    EntryType.model,
    <String, Object?>{
      'summary': '$name:$key ${event.name}',
      'model': name,
      'key': key?.toString(),
      'action': event.name,
      // a new row: its columns (toJson() leaves the hidden ones out); an
      // update: the changed columns, without the hidden ones
      'changes': switch (event) {
        ModelEvent.created => model.toJson(),
        // the rules of toJson(): hidden, visibleFields, makeHidden
        ModelEvent.updated => model.visibleOnly(model.getChanges()),
        _ => null,
      },
    },
    tags: <String>[name, '$name:$key'],
  );
}

/// Records each Redis command of ioredis with its time. Secrets are
/// hidden. Uses `RedisConnection.commandListener`, and still calls the
/// listener that was there.
class RedisWatcher extends Watcher {
  @override
  EntryType get type => EntryType.redis;

  static bool _put = false;

  @override
  void start() {
    if (_put && RedisConnection.commandListener != null) return;
    _put = true;
    RedisCommandListener? previous = RedisConnection.commandListener;
    RedisConnection.commandListener = (List<Object> command, Duration time) {
      previous?.call(command, time);
      if (Telescope.watches(EntryType.redis)) _onCommand(command, time);
    };
  }

  @override
  void stop() {}

  static void _onCommand(List<Object> command, Duration elapsed) {
    if (Telescope.isOwnWork || command.isEmpty) return;
    String text = redisShown(command);
    recordContent(EntryType.redis, <String, Object?>{
      'summary': text,
      'command': text,
      'time': elapsed.inMicroseconds / 1000,
    });
  }
}

/// [command] as text, with no secret: the passwords of `AUTH`, `HELLO`,
/// `MIGRATE`, `CONFIG SET` and `ACL SETUSER`, and the values of a
/// command on a hidden key. Not exported.
String redisShown(List<Object> command) {
  List<String> parts = <String>[for (Object p in command) '$p'];
  String name = parts.first.toUpperCase();
  String hide = Telescope.hidden;
  if (name == 'AUTH' || name == 'HELLO') return '$name $hide';
  if (name == 'ACL' && parts.length > 1) {
    return '$name ${parts[1].toUpperCase()} $hide';
  }
  if (name == 'CONFIG' && parts.length > 1) {
    if (parts[1].toUpperCase() == 'SET') return '$name SET $hide';
  }
  if (name == 'MIGRATE') {
    int auth = parts.indexWhere(
      (String p) => p.toUpperCase() == 'AUTH' || p.toUpperCase() == 'AUTH2',
    );
    if (auth > 0) return '${parts.sublist(0, auth + 1).join(' ')} $hide';
  }
  bool secret = false;
  List<String> out = <String>[parts.first];
  for (String part in parts.skip(1)) {
    String? masked = hiddenKey(part);
    if (masked != null) secret = true;
    out.add(masked ?? part);
  }
  if (!secret) return out.join(' ');
  // a hidden key: show the keys, never a value
  return <String>[
    out.first,
    for (String part in out.skip(1)) part.endsWith(hide) ? part : hide,
  ].join(' ');
}

/// Records each request of dox_http_client: method, url, status, time,
/// headers (hidden ones hidden) and the size of the answer. Uses
/// `DoxHttpClient.requestListener`, and still calls the listener that was
/// there.
class HttpClientWatcher extends Watcher {
  @override
  EntryType get type => EntryType.httpClient;

  static bool _put = false;

  @override
  void start() {
    if (_put && DoxHttpClient.requestListener != null) return;
    _put = true;
    DoxHttpRequestListener? previous = DoxHttpClient.requestListener;
    DoxHttpClient.requestListener =
        (
          String method,
          Uri url,
          Map<String, String> headers,
          DoxHttpClientResponseHead? response,
          Duration time,
        ) {
          previous?.call(method, url, headers, response, time);
          if (Telescope.watches(EntryType.httpClient)) {
            _onRequest(method, url, headers, response, time);
          }
        };
  }

  @override
  void stop() {}

  static void _onRequest(
    String method,
    Uri url,
    Map<String, String> headers,
    DoxHttpClientResponseHead? response,
    Duration time,
  ) {
    String shown = maskUri(url);
    int? status = response?.statusCode;
    recordContent(
      EntryType.httpClient,
      <String, Object?>{
        'summary': '$method $shown',
        'method': method,
        'url': shown,
        'status': status,
        'duration': time.inMicroseconds / 1000,
        'headers': hideHeaders(<String, Object?>{
          for (MapEntry<String, String> e in headers.entries)
            e.key.toLowerCase(): e.value,
        }),
        'response_headers': response == null
            ? null
            : hideHeaders(<String, Object?>{...response.headers}),
        'response_size': response is DoxHttpClientResponse
            ? response.bodyBytes.length
            : null,
      },
      tags: <String>[
        if (status == null) 'failed' else 'status:$status',
        url.host,
      ],
    );
  }
}

/// Records each page render of dox_view: the template name and the
/// names of its data. Uses `ViewEngine.renderListener`, and still calls
/// the listener that was there.
class ViewWatcher extends Watcher {
  @override
  EntryType get type => EntryType.view;

  static bool _put = false;

  @override
  void start() {
    if (_put && ViewEngine.renderListener != null) return;
    _put = true;
    ViewRenderListener? previous = ViewEngine.renderListener;
    ViewEngine.renderListener = (String name, Map<String, Object?> data) {
      previous?.call(name, data);
      if (Telescope.watches(EntryType.view)) {
        recordContent(EntryType.view, <String, Object?>{
          'summary': name,
          'name': name,
          'data': data.keys.toList(),
        });
      }
    };
  }

  @override
  void stop() {}
}

/// Records each page of dox_inertia: the component and the names of
/// its props. Uses `Inertia.renderListener`, and still calls the
/// listener that was there.
class InertiaWatcher extends Watcher {
  @override
  EntryType get type => EntryType.view;

  static bool _put = false;

  @override
  void start() {
    if (_put && Inertia.renderListener != null) return;
    _put = true;
    InertiaRenderListener? previous = Inertia.renderListener;
    Inertia.renderListener = (String component, List<String> props) {
      previous?.call(component, props);
      if (Telescope.watches(EntryType.view)) {
        recordContent(EntryType.view, <String, Object?>{
          'summary': 'Inertia: $component',
          'name': component,
          'inertia': true,
          'data': props,
        });
      }
    };
  }

  @override
  void stop() {}
}
