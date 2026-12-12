import 'dart:async';

import 'package:dox_core/dox_core.dart';

import 'dashboard/dashboard.dart';
import 'telescope_config.dart';

/// Writes one line with the address of the dashboard when the web
/// server has started: `Telescope: http://127.0.0.1:3000/telescope`.
///
/// It waits for the "Server started at ..." line of dox_core (a log
/// listener; the providers start before the server listens) and builds
/// the address like that line does (`Dox.serverUrl`). Only the isolate
/// that starts the server writes that line, so the notice comes once a
/// process. Nothing when Telescope is off or the process is no web
/// server (a queue worker, the scheduler, a command, a test client).
class StartupNotice {
  StartupNotice(this.config);

  final TelescopeConfig config;

  bool _done = false;

  /// listen for the server line; false when it does not (Telescope
  /// is off, or this is no web server)
  bool listen() {
    if (!config.enabled || !Dox().isWebServer) return false;
    Logger.listen(_onLog);
    return true;
  }

  void _onLog(LogEvent event) {
    if (_done ||
        event.tag != 'server' ||
        !'${event.message}'.startsWith('Server started at ')) {
      return;
    }
    _done = true;
    String line = text(Dox.serverUrl(Dox().server.httpServer));
    // the logger calls its listeners before it writes the line: write
    // the notice just after it
    scheduleMicrotask(() => Logger.info(line, null, 'server'));
  }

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
