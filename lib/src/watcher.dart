import 'entry.dart';

/// Records one kind of entry. A watcher listens to a hook of Dox (or of
/// another package) and calls `Telescope.record` with what it saw.
///
/// `Telescope.start` calls [start] of each watcher of
/// `TelescopeConfig.watchers`, once in each isolate. A watcher that is
/// not in the list costs nothing.
/// ```
/// class PingWatcher extends Watcher {
///   @override
///   EntryType get type => EntryType.event;
///
///   @override
///   void start() => Ping.listen(onPing);
///
///   @override
///   void stop() => Ping.removeListener(onPing);
///
///   void onPing(String name) {
///     Telescope.record(type, <String, Object?>{'name': name});
///   }
/// }
/// ```
abstract class Watcher {
  /// the kind of entries this watcher records
  EntryType get type;

  /// add the listener
  void start();

  /// Runs after `setup()` of every provider (`DoxProvider.boot`), for a
  /// hook that another provider clears in its own `setup()`. Optional.
  void boot() {}

  /// remove the listener
  void stop();
}
