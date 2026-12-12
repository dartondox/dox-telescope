import 'package:dox_core/dox_core.dart';

import 'dashboard/dashboard.dart';
import 'startup_notice.dart';
import 'watchers/request_watcher.dart';
import 'telescope.dart';
import 'telescope_config.dart';

/// Turns on dox_telescope in every isolate: the watchers of the config
/// and the dashboard. Extend it in `lib/` so the generated container
/// finds it:
/// ```
/// class AppTelescopeProvider extends TelescopeProvider {
///   AppTelescopeProvider()
///     : super(TelescopeConfig(connection: 'telescope'));
/// }
/// ```
/// When `TelescopeConfig.enabled` is false it adds nothing: no
/// middleware, no listener, no route.
class TelescopeProvider extends DoxProvider {
  TelescopeProvider([TelescopeConfig? config])
    : config = config ?? TelescopeConfig();

  final TelescopeConfig config;

  @override
  void setup() {
    Telescope.start(config);
    if (!config.enabled) return;
    // first: the dashboard and the ignored paths run with no recording
    Dox().addGlobalMiddleware(const TelescopeMiddleware());
    TelescopeDashboard(config).register();
    StartupNotice(config).listen();
  }

  @override
  void boot() => Telescope.boot();

  /// writes the entries that still wait in memory
  @override
  Future<void> shutdown() => Telescope.stop();
}
