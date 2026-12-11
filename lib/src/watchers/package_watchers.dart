import 'package:dox_auth/dox_auth.dart' show Gate, GateResponse;
import 'package:dox_cache/dox_cache.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_mailer/dox_mailer.dart'
    show Address, Mail, Notification, NotificationChannel, SentMessage;
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_scheduler/dox_scheduler.dart';
import 'package:dox_view/dox_view.dart';
import 'package:ioredis/ioredis.dart';

import '../entry.dart';
import '../telescope.dart';
import '../watcher.dart';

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
    Telescope.record(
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
/// `Mail.onSent`, added in `boot()`, after the mail provider ran
/// `Mail.clearHooks()` in its `setup()`.
class MailWatcher extends Watcher {
  @override
  EntryType get type => EntryType.mail;

  static bool _hooked = false;

  @override
  void start() {}

  @override
  void boot() {
    if (_hooked) return;
    _hooked = true;
    Mail.onSent(onSent);
  }

  @override
  void stop() {
    _hooked = false;
  }

  static void onSent(SentMessage sent) {
    if (!Telescope.watches(EntryType.mail)) return;
    String list(List<Address> a) => a.map(_address).join(', ');
    Telescope.record(
      EntryType.mail,
      <String, Object?>{
        'summary': sent.message.subject,
        'subject': sent.message.subject,
        'from': sent.message.from == null ? null : _address(sent.message.from!),
        'to': list(sent.message.to),
        'cc': list(sent.message.cc),
        'bcc': list(sent.message.bcc),
        'message_id': sent.messageId,
        'text': sent.message.text == null
            ? null
            : Telescope.cut(sent.message.text!),
        'html': sent.message.html == null
            ? null
            : Telescope.cut(sent.message.html!),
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
    Telescope.record(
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

  static Future<TaskOutcome> around(ScheduledTask task, TaskRun run) async {
    if (!Telescope.isOn) return run();
    String batch = IncomingEntry.newId();
    Stopwatch watch = Stopwatch()..start();
    TaskOutcome outcome = await Telescope.runInBatch(run, batchId: batch);
    Telescope.record(
      EntryType.schedule,
      <String, Object?>{
        'name': task.name,
        'expression': task.expression.expression,
        'outcome': outcome.name,
        'duration': watch.elapsedMicroseconds / 1000,
      },
      tags: <String>[if (outcome == TaskOutcome.failed) 'failed'],
      batchId: batch,
    );
    return outcome;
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
    Telescope.record(
      EntryType.cache,
      <String, Object?>{
        'summary': '${e.action.name} ${e.key}',
        'type': e.action.name,
        'key': Telescope.cut(e.key),
        'value': Telescope.safe(e.value),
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
    Telescope.record(
      EntryType.model,
      <String, Object?>{
        'summary': '$name:$key ${event.name}',
        'model': name,
        'key': key?.toString(),
        'action': event.name,
        // a new row: its columns (hidden ones stay out); an update: the
        // changed columns
        'changes': switch (event) {
          ModelEvent.created => Telescope.safe(model.toJson()),
          ModelEvent.updated => Telescope.safe(model.getChanges()),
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
    String name = '${command.first}'.toUpperCase();
    bool secret = name == 'AUTH' || name == 'HELLO';
    String text = secret
        ? '$name ${Telescope.hidden}'
        : command.map((Object part) => '$part').join(' ');
    Telescope.record(EntryType.redis, <String, Object?>{
      'summary': Telescope.cut(text),
      'command': Telescope.cut(text),
      'time': elapsed.inMicroseconds / 1000,
    });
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

  static void onRequest(String method, Uri url, int? status, Duration time) {
    // the password of `https://user:pass@host` is not stored
    Uri shown = url.userInfo.isEmpty ? url : url.replace(userInfo: '');
    Telescope.record(
      EntryType.httpClient,
      <String, Object?>{
        'summary': '$method $shown',
        'method': method,
        'url': Telescope.cut('$shown'),
        'status': status,
        'duration': time.inMicroseconds / 1000,
      },
      tags: <String>[
        if (status == null) 'failed' else 'status:$status',
        shown.host,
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
    Telescope.record(EntryType.view, <String, Object?>{
      'summary': name,
      'name': name,
      'data': data.keys.toList(),
    });
  }
}
