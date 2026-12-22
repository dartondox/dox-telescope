/// The `dox` commands of dox_telescope. The `dox` CLI finds this library
/// from the `dox: commands:` key in pubspec.yaml.
library;

import 'package:dox_core/command.dart';

import 'src/commands/telescope_commands.dart';
import 'src/commands/telescope_install_command.dart';

export 'src/commands/telescope_commands.dart';
export 'src/commands/telescope_install_command.dart';

/// every command of this package
final List<Command> commands = <Command>[
  TelescopeInstallCommand(),
  TelescopeTableCommand(),
  TelescopeListCommand(),
  TelescopeShowCommand(),
  ReplayCommand(),
  TelescopePauseCommand(),
  TelescopeResumeCommand(),
  TelescopeMonitorCommand(),
  TelescopeUnmonitorCommand(),
  TelescopePruneCommand(),
  TelescopeClearCommand(),
];
