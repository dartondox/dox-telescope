import 'package:dox_core/dox_core.dart';

import 'dashboard/dashboard.dart';
import 'telescope_config.dart';

/// Writes one line with the address of the dashboard when the web
/// server has started: `Telescope: http://127.0.0.1:3000/telescope`.
///
/// It uses `Dox().onServerStarted`: dox_core runs it once, in the
/// isolate that starts the server, after its "Server started at" line,
/// with the address of that line. Nothing when Telescope is off or the
/// process is no web server (a queue worker, the scheduler, a command, a
/// test client).
class StartupNotice {
  StartupNotice(this.config);

  final TelescopeConfig config;

  /// wait for the server; false when it does not (Telescope is off, or
  /// this is no web server)
  bool listen() {
    if (!config.enabled || !Dox().isWebServer) return false;
    Dox().onServerStarted(started);
    return true;
  }

  /// the server listens at [url]: write the line
  void started(Uri url) => Logger.info(text('$url'), null, 'server');

  /// [serverUrl] as an address to open: a server that listens on every
  /// address (`::`, `0.0.0.0`) is opened at `127.0.0.1`; a specific
  /// host stays, with its port and scheme
  static String openable(String serverUrl) {
    Uri? uri = Uri.tryParse(serverUrl);
    if (uri == null) return serverUrl;
    String host = uri.host;
    bool any = host.isEmpty || host == '::' || host == '0.0.0.0';
    return any ? uri.replace(host: '127.0.0.1').toString() : serverUrl;
  }

  /// the notice for a server at [serverUrl]
  String text(String serverUrl) {
    String url = '${openable(serverUrl)}${TelescopeDashboard(config).base}';
    if (config.authorize == null && !TelescopeConfig.isLocal) {
      return 'Telescope is on, but the dashboard needs '
          'TelescopeConfig.authorize in this environment: $url';
    }
    return 'Telescope: $url';
  }
}
