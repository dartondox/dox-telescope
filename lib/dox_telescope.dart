/// A debug dashboard for Dox apps. It records requests, queries,
/// exceptions, jobs, logs and more, and shows them at `/telescope`.
library;

export 'src/dashboard/dashboard.dart' show TelescopeDashboard;
export 'src/entry.dart';
export 'src/store.dart';
export 'src/telescope.dart';
export 'src/telescope_config.dart';
export 'src/telescope_provider.dart';
export 'src/telescope_tables.dart';
export 'src/watcher.dart';
export 'src/watchers/core_watchers.dart';
export 'src/watchers/package_watchers.dart';
export 'src/watchers/queue_watcher.dart';
export 'src/watchers/request_watcher.dart';
