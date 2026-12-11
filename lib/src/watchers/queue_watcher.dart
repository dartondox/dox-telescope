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
    QueueEventType.exceptionOccurred,
    QueueEventType.processed,
    QueueEventType.failed,
    QueueEventType.released,
  ];

  @override
  void start() {
    if (!JobMiddleware.global.contains(_middleware)) {
      JobMiddleware.global.add(_middleware);
    }
    // QueueEvent has no removeListener, and `forgetListeners()` drops
    // all. So each start adds new listeners of a new generation; the
    // ones of an older start do nothing. No event is recorded twice.
    int mine = ++_generation;
    for (QueueEventType t in _events) {
      QueueEvent.listen(t, (QueueEvent e) {
        if (mine == _generation) onEvent(e);
      });
    }
  }

  static int _generation = 0;

  @override
  void stop() => JobMiddleware.global.remove(_middleware);

  static void onEvent(QueueEvent e) {
    DoxJob? job = e.job;
    if (e.type == QueueEventType.processing) {
      if (job != null) _JobBatch.inWorker[job] = true;
      return;
    }
    if (e.type == QueueEventType.exceptionOccurred) {
      // a try failed and the job goes back: its error, in its batch
      Object? error = e.error;
      StackTrace? stack = e.stack;
      if (error != null &&
          stack != null &&
          Telescope.watches(EntryType.exception)) {
        ExceptionWatcher.record(
          error,
          stack,
          batchId:
              (job == null ? null : _JobBatch.batchOf[job]) ??
              IncomingEntry.newId(),
        );
      }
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

  /// record one state of a job. A failed job is also an exception. It
  /// never throws.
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
    try {
      _record(
        status: status,
        job: job,
        name: name,
        id: id,
        queue: queue,
        attempts: attempts,
        delay: delay,
        error: error,
        stack: stack,
      );
    } catch (_) {
      // a record never fails the job
    }
  }

  static void _record({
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
    bool pending = status == 'pending';
    // a job that failed before it ran (it can not be read, no try left)
    // has no batch yet: it gets one, so a worker process keeps it
    // pending: the batch of the request (or job) that pushed it, or a
    // new one (a chain pushed by a worker outside a job)
    String batch = pending
        ? Telescope.currentBatchId ?? IncomingEntry.newId()
        : (job == null ? null : _JobBatch.batchOf[job]) ??
              IncomingEntry.newId();
    Stopwatch? watch = job == null ? null : _JobBatch.watchOf[job];
    if (status == 'failed' && error != null && stack != null) {
      ExceptionWatcher.record(error, stack, batchId: batch);
    }
    recordContent(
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
      batchId: batch,
    );
    // the run of the job ended: its entries may be written
    if (!pending) {
      Telescope.endBatch(batch);
    }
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
      return Queue.config.jobs.byType(job.runtimeType)?.encode(job);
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

  /// It never throws its own error: a global middleware that throws
  /// would fail the job.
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

  static int _generation = 0;

  /// new listeners of a new generation at each start, see [JobWatcher]
  @override
  void start() {
    int mine = ++_generation;
    void listener(QueueEvent e) {
      if (mine == _generation) onEvent(e);
    }

    for (QueueEventType t in <QueueEventType>[
      QueueEventType.batchDispatched,
      QueueEventType.batchFinished,
      QueueEventType.batchFailed,
      QueueEventType.batchCancelled,
    ]) {
      QueueEvent.listen(t, listener);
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
    recordContent(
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
      // the counting process may be a worker, outside any job
      batchId: Telescope.currentBatchId ?? IncomingEntry.newId(),
    );
  }
}
