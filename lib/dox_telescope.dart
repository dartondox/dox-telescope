/// A debug dashboard for Dox apps. It records requests, queries,
/// exceptions, jobs, logs and more, and shows them at `/telescope`.
library;

export 'src/entry.dart' show EntryType, IncomingEntry, TelescopeEntry;
export 'src/telescope.dart' show Telescope;
export 'src/telescope_config.dart';
export 'src/telescope_provider.dart';
export 'src/telescope_tables.dart';
export 'src/watcher.dart';
export 'src/watchers/core_watchers.dart'
    show
        DumpWatcher,
        EventWatcher,
        ExceptionWatcher,
        LogWatcher,
        QueryWatcher,
        defaultWatchers;
export 'src/watchers/package_watchers.dart'
    show
        CacheWatcher,
        GateWatcher,
        HttpClientWatcher,
        InertiaWatcher,
        MailWatcher,
        ModelWatcher,
        NotificationWatcher,
        RedisWatcher,
        ScheduleWatcher,
        ViewWatcher;
export 'src/watchers/queue_watcher.dart' show BatchWatcher, JobWatcher;
export 'src/watchers/request_watcher.dart' show RequestWatcher;
