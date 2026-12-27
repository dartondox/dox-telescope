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
/// For a `ShouldBeEncrypted` job, `encrypted` is stored in place of its
/// data and of its error texts.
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
    // one listener for each type; a second start does not add more, and
    // after `QueueEvent.forgetListeners()` it is added again
    for (QueueEventType t in _events) {
      QueueEvent.removeListener(t, _onEvent);
      QueueEvent.listen(t, _onEvent);
    }
  }

  @override
  void stop() {
    JobMiddleware.global.remove(_middleware);
    for (QueueEventType t in _events) {
      QueueEvent.removeListener(t, _onEvent);
    }
  }

  static void _onEvent(QueueEvent e) {
    DoxJob? job = e.job;
    Object? thrown = e.error;
    if (thrown != null) {
      if (job is ShouldBeEncrypted) {
        keepSecret(thrown);
      } else if (job == null && _isKnown(e.name)) {
        // the data was read but not decoded: the error can quote it, and
        // the job can be an encrypted one
        keepSecret(thrown, '${thrown.runtimeType}: the job can not be read');
      }
    }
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
        recordException(
          error,
          stack,
          batchId:
              (job == null ? null : _JobBatch.batchOf[job]) ?? newEntryId(),
        );
      }
      return;
    }
    _recordJob(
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

  /// true when the registry has a job class with [name]
  static bool _isKnown(String? name) {
    try {
      return name != null && Queue.config.jobs.byName(name) != null;
    } catch (_) {
      return false;
    }
  }

  /// record one state of a job. A failed job is also an exception. It
  /// never throws.
  static void _recordJob({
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
        ? Telescope.currentBatchId ?? newEntryId()
        : (job == null ? null : _JobBatch.batchOf[job]) ?? newEntryId();
    Stopwatch? watch = job == null ? null : _JobBatch.watchOf[job];
    if (status == 'failed' && error != null && stack != null) {
      recordException(error, stack, batchId: batch);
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
        // before the data: large data can fill the entry, and the fields
        // after it are cut
        'error': error == null ? null : Telescope.cut('$error'),
        'data': job == null
            ? null
            : job is ShouldBeEncrypted
            ? encrypted
            : _data(job),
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
    if (job is ShouldBeEncrypted) {
      JobNext run = next;
      // before the queue logs or reports the error
      next = () async {
        try {
          await run();
        } catch (error) {
          keepSecret(error);
          rethrow;
        }
      };
    }
    String batch = newEntryId();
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
      JobWatcher._recordJob(
        job: job,
        status: 'failed',
        attempts: 1,
        error: error,
        stack: stack,
      );
      rethrow;
    }
    JobWatcher._recordJob(job: job, status: 'processed', attempts: 1);
  }
}

/// Records the batches of dox_queue: dispatched, finished, failed and
/// cancelled, with their counts.
class BatchWatcher extends Watcher {
  @override
  EntryType get type => EntryType.batch;

  static const List<QueueEventType> _events = <QueueEventType>[
    QueueEventType.batchDispatched,
    QueueEventType.batchFinished,
    QueueEventType.batchFailed,
    QueueEventType.batchCancelled,
  ];

  /// one listener for each type, see [JobWatcher]
  @override
  void start() {
    for (QueueEventType t in _events) {
      QueueEvent.removeListener(t, _onEvent);
      QueueEvent.listen(t, _onEvent);
    }
  }

  @override
  void stop() {
    for (QueueEventType t in _events) {
      QueueEvent.removeListener(t, _onEvent);
    }
  }

  static void _onEvent(QueueEvent e) {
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
      batchId: Telescope.currentBatchId ?? newEntryId(),
    );
  }
}
