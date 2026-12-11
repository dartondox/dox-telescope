import 'package:dox_auth/dox_auth.dart' show Gate, GateResponse;
import 'package:dox_cache/dox_cache.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_inertia/dox_inertia.dart' show Inertia;
import 'package:dox_mailer/dox_mailer.dart'
    show Address, Mail, Notification, NotificationChannel, SentMessage;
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

/// Records each check of the `Gate` of dox_auth: ability, result and
/// user. Uses `Gate.after`.
class GateWatcher extends Watcher {
  @override
  EntryType get type => EntryType.gate;

  static bool _hooked = false;

  @override
  void start() {
    // ponytail: Gate has no way to remove a hook; it stays and checks
    // Telescope.watches. `Gate.flush()` (tests) removes it.
    if (_hooked) return;
    _hooked = true;
    Gate.after<Object?>(onCheck);
  }

  @override
  void stop() {}

  static void onCheck(Object? user, String ability, GateResponse res) {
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
  void start() => Mail.onSent(onSent);

  @override
  void boot() => Mail.onSent(onSent);

  // ponytail: Mail has no way to remove one hook; it stays and checks
  // Telescope.watches
  @override
  void stop() {}

  static void onSent(SentMessage sent) {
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

/// Records each notification of dox_mailer, per channel.
class NotificationWatcher extends Watcher {
  @override
  EntryType get type => EntryType.notification;

  @override
  void start() => Notification.sentListener = onSent;

  @override
  void stop() {
    if (Notification.sentListener == onSent) {
      Notification.sentListener = null;
    }
  }

  static void onSent(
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
/// outcome and time. Each run is a batch, so its queries and logs show
/// on its page. Uses `Scheduler.around`.
class ScheduleWatcher extends Watcher {
  @override
  EntryType get type => EntryType.schedule;

  @override
  void start() => Scheduler.around = around;

  @override
  void stop() {
    if (Scheduler.around == around) Scheduler.around = null;
  }

  /// the error of each failed run, by batch
  static final Map<String, String> _errors = <String, String>{};

  /// the tasks that have the failure hook of Telescope
  static final Expando<bool> _hooked = Expando<bool>('telescope task');

  static Future<TaskOutcome> around(ScheduledTask task, TaskRun run) async {
    if (!Telescope.isOn) return run();
    if (_hooked[task] != true) {
      _hooked[task] = true;
      task.failureHooks.add(_failed);
    }
    String batch = IncomingEntry.newId();
    Stopwatch watch = Stopwatch()..start();
    TaskOutcome outcome = await Telescope.runInBatch(run, batchId: batch);
    try {
      recordContent(
        EntryType.schedule,
        <String, Object?>{
          'name': task.name,
          'expression': task.expression.expression,
          'outcome': outcome.name,
          'duration': watch.elapsedMicroseconds / 1000,
          'error': _errors.remove(batch),
        },
        tags: <String>[if (outcome == TaskOutcome.failed) 'failed'],
        batchId: batch,
      );
    } finally {
      Telescope.endBatch(batch);
    }
    return outcome;
  }

  /// the failure hook: it runs in the batch of the run
  static void _failed(Object error, StackTrace stack) {
    String? batch = Telescope.currentBatchId;
    if (batch == null) return;
    _errors[batch] = Telescope.cut('$error');
    ExceptionWatcher.record(error, stack);
  }
}

/// Records the cache calls of dox_cache: hit, missed, set and forget,
/// with the key and the value. Uses `CacheStore.listen`.
class CacheWatcher extends Watcher {
  @override
  EntryType get type => EntryType.cache;

  @override
  void start() => CacheStore.listen(onCache);

  @override
  void stop() => CacheStore.removeListener(onCache);

  static void onCache(CacheEvent e) {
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
  void start() => Model.listenEvents(onEvent);

  @override
  void stop() => Model.removeEventListener(onEvent);

  static const Set<ModelEvent> _kept = <ModelEvent>{
    ModelEvent.created,
    ModelEvent.updated,
    ModelEvent.deleted,
    ModelEvent.restored,
    ModelEvent.forceDeleted,
  };

  static void onEvent(ModelEvent event, Model<dynamic> model) {
    if (!_kept.contains(event) || Telescope.isOwnWork) return;
    String name = '${model.runtimeType}';
    Object? key = model.tempIdValue;
    recordContent(
      EntryType.model,
      <String, Object?>{
        'summary': '$name:$key ${event.name}',
        'model': name,
        'key': key?.toString(),
        'action': event.name,
        // a new row: its columns (hidden ones stay out); an update: the
        // changed columns
        'changes': switch (event) {
          ModelEvent.created => model.toJson(),
          ModelEvent.updated => model.getChanges(),
          _ => null,
        },
      },
      tags: <String>[name, '$name:$key'],
    );
  }
}

/// Records each Redis command of ioredis with its time. The values of
/// `AUTH` are hidden. Uses `RedisConnection.commandListener`.
class RedisWatcher extends Watcher {
  @override
  EntryType get type => EntryType.redis;

  @override
  void start() => RedisConnection.commandListener = onCommand;

  @override
  void stop() {
    if (RedisConnection.commandListener == onCommand) {
      RedisConnection.commandListener = null;
    }
  }

  static void onCommand(List<Object> command, Duration elapsed) {
    if (Telescope.isOwnWork || command.isEmpty) return;
    String text = shown(command);
    recordContent(EntryType.redis, <String, Object?>{
      'summary': text,
      'command': text,
      'time': elapsed.inMicroseconds / 1000,
    });
  }

  /// [command] as text, with no secret: the passwords of `AUTH`,
  /// `HELLO`, `MIGRATE`, `CONFIG SET` and `ACL SETUSER`, and the values
  /// of a command on a hidden key
  static String shown(List<Object> command) {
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
}

/// Records each request of dox_http_client: method, url, status and
/// time. Uses `DoxHttpClient.requestListener`.
class HttpClientWatcher extends Watcher {
  @override
  EntryType get type => EntryType.httpClient;

  @override
  void start() => DoxHttpClient.requestListener = onRequest;

  @override
  void stop() {
    if (DoxHttpClient.requestListener == onRequest) {
      DoxHttpClient.requestListener = null;
    }
  }

  static void onRequest(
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
/// names of its data. Uses `ViewEngine.renderListener`.
class ViewWatcher extends Watcher {
  @override
  EntryType get type => EntryType.view;

  @override
  void start() => ViewEngine.renderListener = onRender;

  @override
  void stop() {
    if (ViewEngine.renderListener == onRender) {
      ViewEngine.renderListener = null;
    }
  }

  static void onRender(String name, Map<String, Object?> data) {
    recordContent(EntryType.view, <String, Object?>{
      'summary': name,
      'name': name,
      'data': data.keys.toList(),
    });
  }
}

/// Records each page of dox_inertia: the component and the names of
/// its props. Uses `Inertia.renderListener`.
class InertiaWatcher extends Watcher {
  @override
  EntryType get type => EntryType.view;

  @override
  void start() => Inertia.renderListener = onRender;

  @override
  void stop() {
    if (Inertia.renderListener == onRender) Inertia.renderListener = null;
  }

  static void onRender(String component, List<String> props) {
    recordContent(EntryType.view, <String, Object?>{
      'summary': 'Inertia: $component',
      'name': component,
      'inertia': true,
      'data': props,
    });
  }
}
