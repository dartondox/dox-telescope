/// The `dox` commands of dox_telescope. The `dox` CLI finds this library
/// from the `dox: commands:` key in pubspec.yaml.
library;

import 'package:dox_core/command.dart';

import 'src/commands/telescope_commands.dart';

export 'src/commands/telescope_commands.dart';

/// every command of this package
final List<Command> commands = <Command>[
  TelescopeTableCommand(),
  TelescopePruneCommand(),
  TelescopeClearCommand(),
];
