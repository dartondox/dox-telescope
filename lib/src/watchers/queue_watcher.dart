import 'package:dox_queue/dox_queue.dart';

import '../entry.dart';
import '../telescope.dart';
import '../watcher.dart';
import 'core_watchers.dart';

/// Records the jobs of dox_queue: `pending` when a job is pushed (in the
/// batch of the request that pushed it), then `processed`, `failed` or
/// `released` (a retry) when a worker ran it. Each run is a batch of its
/// own, so the queries, logs and exceptions of the job show on its page.
/// A failed job is also recorded on the Exceptions page.
///
/// It adds a `JobMiddleware.global` and listens to `QueueEvent`. In an
/// app with no queue nothing happens.
class JobWatcher extends Watcher {
  late final _JobBatch _middleware = _JobBatch();

  @override
  EntryType get type => EntryType.job;

  static const List<QueueEventType> _events = <QueueEventType>[
    QueueEventType.queued,
    QueueEventType.processing,
    QueueEventType.processed,
    QueueEventType.failed,
    QueueEventType.released,
  ];

  @override
  void start() {
    if (!JobMiddleware.global.contains(_middleware)) {
      JobMiddleware.global.add(_middleware);
    }
    if (_listening) return;
    // ponytail: QueueEvent has no removeListener; the listener stays and
    // checks Telescope.watches, so a stopped watcher records nothing
    _listening = true;
    for (QueueEventType t in _events) {
      QueueEvent.listen(t, onEvent);
    }
  }

  static bool _listening = false;

  @override
  void stop() => JobMiddleware.global.remove(_middleware);

  static void onEvent(QueueEvent e) {
    DoxJob? job = e.job;
    if (e.type == QueueEventType.processing) {
      if (job != null) _JobBatch.inWorker[job] = true;
      return;
    }
    record(
      job: job,
      name: e.name,
      id: e.id,
      queue: e.queue,
      attempts: e.attempts,
      delay: e.delay,
      error: e.error,
      stack: e.stack,
      status: switch (e.type) {
        QueueEventType.queued => 'pending',
        QueueEventType.processed => 'processed',
        QueueEventType.failed => 'failed',
        _ => 'released',
      },
    );
  }

  /// record one state of a job. A failed job is also an exception.
  static void record({
    required String status,
    DoxJob? job,
    String? name,
    String? id,
    String? queue,
    int attempts = 0,
    Duration? delay,
    Object? error,
    StackTrace? stack,
  }) {
    if (!Telescope.watches(EntryType.job) || Telescope.isOwnWork) return;
    String? batch = job == null ? null : _JobBatch.batchOf[job];
    Stopwatch? watch = job == null ? null : _JobBatch.watchOf[job];
    if (status == 'failed' && error != null && stack != null) {
      ExceptionWatcher.record(error, stack, batchId: batch);
    }
    Telescope.record(
      EntryType.job,
      <String, Object?>{
        'name': name ?? '${job?.runtimeType}',
        'job_id': id,
        'queue': queue ?? job?.queue,
        'connection': _connection(),
        'status': status,
        'attempts': attempts,
        'tries': job?.tries,
        'duration': status == 'pending' || watch == null
            ? null
            : watch.elapsedMicroseconds / 1000,
        'delay': delay?.inSeconds,
        'data': job == null ? null : _data(job),
        'error': error == null ? null : Telescope.cut('$error'),
      },
      tags: <String>[status, if (job != null) '${job.runtimeType}'],
      batchId: status == 'pending' ? null : batch,
    );
  }

  static String? _connection() {
    try {
      return Queue.config.driver;
    } catch (_) {
      return null;
    }
  }

  /// the constructor values of [job], from its codec
  static Object? _data(DoxJob job) {
    try {
      return Telescope.safe(
        Queue.config.jobs.byType(job.runtimeType)?.encode(job),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Runs each job in a batch of its own and times it.
class _JobBatch extends JobMiddleware {
  static final Expando<String> batchOf = Expando<String>('telescope batch');
  static final Expando<Stopwatch> watchOf = Expando<Stopwatch>(
    'telescope job time',
  );

  /// set for a job that a worker runs: its queue events tell the end
  static final Expando<bool> inWorker = Expando<bool>('telescope worker');

  @override
  Future<void> handle(DoxJob job, JobNext next) async {
    if (!Telescope.isOn) return next();
    String batch = IncomingEntry.newId();
    batchOf[job] = batch;
    watchOf[job] = Stopwatch()..start();
    if (inWorker[job] == true) {
      return Telescope.runInBatch(next, batchId: batch);
    }
    // run at once (`dispatchSync`, the `sync` driver): no queue event
    // comes, so the end is recorded here
    try {
      await Telescope.runInBatch(next, batchId: batch);
    } catch (error, stack) {
      JobWatcher.record(
        job: job,
        status: 'failed',
        attempts: 1,
        error: error,
        stack: stack,
      );
      rethrow;
    }
    JobWatcher.record(job: job, status: 'processed', attempts: 1);
  }
}

/// Records the batches of dox_queue: dispatched, finished, failed and
/// cancelled, with their counts.
class BatchWatcher extends Watcher {
  @override
  EntryType get type => EntryType.batch;

  static bool _listening = false;

  @override
  void start() {
    if (_listening) return;
    _listening = true;
    for (QueueEventType t in <QueueEventType>[
      QueueEventType.batchDispatched,
      QueueEventType.batchFinished,
      QueueEventType.batchFailed,
      QueueEventType.batchCancelled,
    ]) {
      QueueEvent.listen(t, onEvent);
    }
  }

  @override
  void stop() {}

  static void onEvent(QueueEvent e) {
    Batch? batch = e.batch;
    if (batch == null || !Telescope.watches(EntryType.batch)) return;
    String status = switch (e.type) {
      QueueEventType.batchDispatched => 'dispatched',
      QueueEventType.batchFinished => 'finished',
      QueueEventType.batchFailed => 'failed',
      _ => 'cancelled',
    };
    Telescope.record(
      EntryType.batch,
      <String, Object?>{
        'summary': '${batch.name.isEmpty ? batch.id : batch.name} $status',
        'batch_id': batch.id,
        'name': batch.name,
        'status': status,
        'total_jobs': batch.totalJobs,
        'pending_jobs': batch.pendingJobs,
        'failed_jobs': batch.failedJobs,
        'error': e.error == null ? null : Telescope.cut('${e.error}'),
      },
      tags: <String>[status, if (status == 'failed') 'failed'],
    );
  }
}
