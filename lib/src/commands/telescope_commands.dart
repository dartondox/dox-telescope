import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox_core/command.dart';
import 'package:dox_core/dox_core.dart' show Env;
import 'package:dox_orm/dox_orm.dart';

import '../dashboard/timeline.dart';
import '../dashboard/trace_totals.dart';
import '../dashboard/trace_view.dart';
import '../entry.dart';
import '../replay.dart';
import '../search_query.dart';
import '../store.dart';
import '../telescope_config.dart';

/// `dox telescope:table`: write a migration that makes the tables of
/// dox_telescope (`TelescopeTables`).
class TelescopeTableCommand extends Command {
  /// [migrations] is `MigrationFile()` (`db/migration`) by default
  TelescopeTableCommand({MigrationFile? migrations})
    : _migrations = migrations ?? MigrationFile();

  final MigrationFile _migrations;

  @override
  String get name => 'telescope:table';

  @override
  String get description => 'Create a migration for the Telescope tables';

  @override
  Future<void> run(List<String> args) async {
    if (args.isNotEmpty) {
      print('Unknown option "${args.first}". Usage: dox $usage');
      exitCode = 1;
      return;
    }
    String? path = _migrations.create(migrationName, source);
    if (path == null) {
      print('A create_telescope_tables migration is already in db/migration.');
      exitCode = 1;
      return;
    }
    String file = File(path).uri.pathSegments.last;
    print('\x1B[32m$file migration created successfully.\x1B[0m');
    print('Run `dox migrate` to make the tables.');
  }

  /// the name of the migration, after its time stamp
  static const String migrationName = 'create_telescope_tables';

  /// the migration file
  static const String source = '''
// ignore_for_file: file_names
import 'package:dox_migration/dox_migration.dart';
import 'package:dox_telescope/dox_telescope.dart';

/// The tables of dox_telescope.
class CreateTelescopeTables extends Migration {
  @override
  Future<void> up(Schema schema) async {
    await TelescopeTables.up(schema);
  }

  @override
  Future<void> down(Schema schema) async {
    await TelescopeTables.down(schema);
  }
}
''';
}

/// The database of the `dox` commands. The first one that is set:
/// `--url=<database url>`, the env key `TELESCOPE_DATABASE_URL` (for
/// tables on another connection than the default one), then the
/// database of the migrations: `DATABASE_URL`, or `DB_CONNECTION`,
/// `DB_HOST`, `DB_PORT`, `DB_USERNAME`, `DB_PASSWORD` and `DB_DATABASE`.
abstract class _TelescopeDbCommand extends Command {
  /// [driver] for tests; else one is opened from the options or `.env`
  _TelescopeDbCommand({this.driver});

  final DBDriver? driver;

  /// true for a command that runs only in the local environments
  bool get localOnly => false;

  Future<void> work(TelescopeStore store, List<String> args);

  @override
  Future<void> run(List<String> args) async {
    List<String> rest = <String>[
      for (String a in args)
        if (!a.startsWith('--url=')) a,
    ];
    String? url;
    for (String a in args) {
      if (a.startsWith('--url=')) url = a.substring(6);
    }
    DBDriver? given = driver;
    DBDriver db;
    try {
      if (localOnly && !TelescopeConfig.isLocal) {
        throw ArgumentError(
          '$name runs only when APP_ENV is development, local, test or testing: '
          'the entries can hold user data.',
        );
      }
      db = given ?? _open(_config(url));
    } on ArgumentError catch (error) {
      _fail('${error.message}');
      return;
    } on FormatException catch (error) {
      _fail('The database url is not valid: ${error.message}');
      return;
    } on UnsupportedError catch (error) {
      _fail('${error.message}');
      return;
    } catch (error) {
      // for example a .env that can not be read
      _fail('The database could not be opened: $error');
      return;
    }
    // the store runs on the default connection: [db] for this command
    SqlQueryBuilder sql = SqlQueryBuilder();
    DBDriver? before = _defaultOf(sql);
    sql.dbDriver = db;
    // the SQL log goes to stdout too: it would break the JSON
    bool debug = sql.debug;
    sql.debug = false;
    try {
      await work(TelescopeStore(null), rest);
    } on ArgumentError catch (error) {
      _fail('${error.message}');
    } catch (error) {
      // a database error: no connection, or no table
      _fail(
        'The Telescope tables could not be used: $error\n'
        'Make sure that the database runs and that `dox migrate` made the tables.',
      );
    } finally {
      sql.debug = debug;
      if (before != null) sql.dbDriver = before;
      if (given == null) await db.close();
    }
  }

  /// stdout is for the result only, so a script can parse it
  void _fail(String message) {
    stderr.writeln(message);
    exitCode = 1;
  }

  static DBDriver _open(ConnectionConfig config) {
    String file = config.database;
    // SQLite would make an empty database
    if (config.driver == Driver.sqlite &&
        file != ':memory:' &&
        !File(file).existsSync()) {
      throw ArgumentError('There is no database file "$file".');
    }
    return config.createDriver();
  }

  static DBDriver? _defaultOf(SqlQueryBuilder sql) {
    try {
      return sql.dbDriver;
    } catch (_) {
      return null;
    }
  }

  static ConnectionConfig _config(String? url) {
    Env().load();
    String get(String key, String fallback) {
      String value = Env.get<String>(key);
      return value.isEmpty ? fallback : value;
    }

    String own = url ?? get('TELESCOPE_DATABASE_URL', '');
    if (own.isNotEmpty) return ConnectionConfig.fromUrl(own);
    // ponytail: the same keys as DbConnection.config of dox_migration,
    // which is not exported
    String main = get('DATABASE_URL', '');
    if (main.isNotEmpty) return ConnectionConfig.fromUrl(main);
    String name = get('DB_CONNECTION', 'sqlite');
    Driver driver = switch (name) {
      'mysql' => Driver.mysql,
      'postgres' => Driver.postgres,
      'sqlite' => Driver.sqlite,
      _ => throw ArgumentError(
        'DB_CONNECTION is "$name": use sqlite, postgres or mysql.',
      ),
    };
    bool mysql = driver == Driver.mysql;
    return ConnectionConfig(
      driver: driver,
      host: get('DB_HOST', 'localhost'),
      port: int.parse(get('DB_PORT', mysql ? '3306' : '5432')),
      user: get('DB_USERNAME', mysql ? 'root' : 'postgres'),
      password: get('DB_PASSWORD', mysql ? '' : 'postgres'),
      database: get(
        'DB_DATABASE',
        get('DB_NAME', driver == Driver.sqlite ? 'db/dox.sqlite' : 'dox'),
      ),
      debug: false,
    );
  }
}

/// `dox telescope:prune [--hours=24]`: remove the entries older than
/// the hours.
class TelescopePruneCommand extends _TelescopeDbCommand {
  TelescopePruneCommand({super.driver});

  @override
  String get name => 'telescope:prune';

  @override
  String get description => 'Remove old Telescope entries';

  @override
  String get usage => 'telescope:prune [--hours=24] [--url=<database url>]';

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    int hours = 24;
    for (String arg in args) {
      int? value = arg.startsWith('--hours=')
          ? int.tryParse(arg.substring(8))
          : null;
      if (value == null || value < 0) {
        throw ArgumentError('Usage: dox $usage');
      }
      hours = value;
    }
    await store.pruneBefore(
      DateTime.now().toUtc().subtract(Duration(hours: hours)),
    );
    print('Removed the Telescope entries older than $hours hours.');
  }
}

/// `dox telescope:clear`: remove every entry.
class TelescopeClearCommand extends _TelescopeDbCommand {
  TelescopeClearCommand({super.driver});

  @override
  String get name => 'telescope:clear';

  @override
  String get description => 'Remove all Telescope entries';

  @override
  String get usage => 'telescope:clear [--url=<database url>]';

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    if (args.isNotEmpty) throw ArgumentError('Usage: dox $usage');
    await store.clear();
    print('Removed all Telescope entries.');
  }
}

/// `dox telescope:pause`: stop the recording in every process, as the
/// button of the dashboard does.
class TelescopePauseCommand extends _TelescopeDbCommand {
  TelescopePauseCommand({super.driver});

  @override
  String get name => 'telescope:pause';

  @override
  String get description => 'Pause the recording of Telescope';

  @override
  String get usage => 'telescope:pause [--url=<database url>]';

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    if (args.isNotEmpty) throw ArgumentError('Usage: dox $usage');
    await store.setPaused(true);
    print('The recording is paused. Start it with `dox telescope:resume`.');
  }
}

/// `dox telescope:resume`: start the recording again.
class TelescopeResumeCommand extends _TelescopeDbCommand {
  TelescopeResumeCommand({super.driver});

  @override
  String get name => 'telescope:resume';

  @override
  String get description => 'Resume the recording of Telescope';

  @override
  String get usage => 'telescope:resume [--url=<database url>]';

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    if (args.isNotEmpty) throw ArgumentError('Usage: dox $usage');
    await store.setPaused(false);
    print('The recording is on.');
  }
}

/// [args] as one tag, as it is stored. The tag of the pause switch is no
/// tag of the user.
String _tagOf(List<String> args, String usage) {
  String tag = args.length == 1 ? fitTag(args.single.trim()) : '';
  if (tag.isEmpty || tag.startsWith('--') || tag == TelescopeStore.pausedTag) {
    throw ArgumentError('Usage: dox $usage');
  }
  return tag;
}

/// `dox telescope:monitor [tag]`: always store the entries with a tag.
/// With no tag: print the monitored tags as JSON.
class TelescopeMonitorCommand extends _TelescopeDbCommand {
  TelescopeMonitorCommand({super.driver});

  @override
  String get name => 'telescope:monitor';

  @override
  String get description => 'Monitor a tag, or print the monitored tags';

  @override
  String get usage => 'telescope:monitor [tag] [--url=<database url>]';

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    if (args.isEmpty) {
      var (_, Set<String> tags) = await store.state();
      print(jsonEncode(<String, Object?>{'tags': tags.toList()..sort()}));
      return;
    }
    String tag = _tagOf(args, usage);
    await store.monitor(tag);
    print('Telescope monitors the tag "$tag".');
  }
}

/// `dox telescope:unmonitor <tag>`: stop monitoring a tag.
class TelescopeUnmonitorCommand extends _TelescopeDbCommand {
  TelescopeUnmonitorCommand({super.driver});

  @override
  String get name => 'telescope:unmonitor';

  @override
  String get description => 'Stop monitoring a tag';

  @override
  String get usage => 'telescope:unmonitor <tag> [--url=<database url>]';

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    String tag = _tagOf(args, usage);
    var (_, Set<String> tags) = await store.state();
    if (!tags.contains(tag)) {
      throw ArgumentError('The tag "$tag" is not monitored.');
    }
    await store.unmonitor(tag);
    print('Telescope does not monitor the tag "$tag" now.');
  }
}

/// A command that prints entries as JSON, for a coding agent or a script.
/// It reads only. The entries can hold user data (SQL values, log lines),
/// so it runs only in the local environments.
abstract class _TelescopeReadCommand extends _TelescopeDbCommand {
  _TelescopeReadCommand({super.driver});

  @override
  bool get localOnly => true;

  /// what a list and a trace show of [e]
  static Map<String, Object?> _brief(StoredEntry e) {
    var (String label, String detail) = TraceExplorer.labelOf(e);
    return <String, Object?>{
      'id': e.uuid,
      'type': e.type?.slug,
      'label': label,
      if (detail.isNotEmpty) 'detail': detail,
      if (e.durationUs != null) 'duration_ms': _ms(e.durationUs!),
      if (TraceExplorer.isError(e)) 'error': true,
      if (TraceExplorer.isSlow(e)) 'slow': true,
    };
  }

  static num _ms(int us) => us / 1000;

  static void _print(Map<String, Object?> value) => print(jsonEncode(value));
}

/// `dox telescope:list [type]`: the newest entries of a type as JSON.
/// With no type: how many entries each type has, and if the recording is
/// paused.
class TelescopeListCommand extends _TelescopeReadCommand {
  TelescopeListCommand({super.driver});

  @override
  String get name => 'telescope:list';

  @override
  String get description => 'Print the newest Telescope entries as JSON';

  @override
  String get usage =>
      'telescope:list [type] [--search=<terms>] [--limit=20] [--page=1] '
      '[--url=<database url>]';

  /// the most entries of one page
  static const int maxLimit = 200;

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    if (args.isEmpty) {
      var (bool paused, _) = await store.state();
      _TelescopeReadCommand._print(<String, Object?>{
        'paused': paused,
        'types': await store.typeCounts(),
      });
      return;
    }
    List<String> names = <String>[
      for (String a in args)
        if (!a.startsWith('--')) a,
    ];
    EntryType? type = names.length == 1
        ? EntryType.fromSlug(names.single)
        : null;
    if (type == null) {
      throw ArgumentError(
        '${names.isEmpty ? 'Give a type' : 'Unknown type "${names.join(' ')}"'}. Usage: dox $usage\n'
        'Types: ${EntryType.values.map((EntryType t) => t.slug).join(', ')}',
      );
    }
    String search = '';
    int limit = 20;
    int page = 1;
    for (String arg in args) {
      if (!arg.startsWith('--')) continue;
      if (arg.startsWith('--search=')) {
        search = arg.substring(9);
      } else if (arg.startsWith('--limit=')) {
        limit = _number(arg.substring(8), maxLimit);
      } else if (arg.startsWith('--page=')) {
        page = _number(arg.substring(7), 100000);
      } else {
        throw ArgumentError('Unknown option "$arg". Usage: dox $usage');
      }
    }
    SearchQuery query = SearchQuery.parse(search);
    if (query.cut) {
      // the terms that are left would find entries that do not match
      throw ArgumentError(
        'The search is too long. Use at most ${SearchQuery.maxTerms} terms '
        'and ${SearchQuery.maxLength} characters.',
      );
    }
    List<StoredEntry> entries = await store.list(
      type,
      query: query,
      page: page,
      perPage: limit,
    );
    _TelescopeReadCommand._print(<String, Object?>{
      'total': await store.count(type, query: query),
      'page': page,
      'entries': <Map<String, Object?>>[
        for (StoredEntry e in entries)
          <String, Object?>{
            ..._TelescopeReadCommand._brief(e),
            'time': e.createdAt?.toIso8601String(),
          },
      ],
    });
  }

  int _number(String text, int max) {
    int? value = int.tryParse(text);
    if (value == null || value < 1 || value > max) {
      throw ArgumentError('"$text" is not a number from 1 to $max.');
    }
    return value;
  }
}

/// `dox telescope:show <id>`: one entry in full, and the trace of its
/// request, job or task, as JSON.
class TelescopeShowCommand extends _TelescopeReadCommand {
  TelescopeShowCommand({super.driver});

  @override
  String get name => 'telescope:show';

  @override
  String get description => 'Print a Telescope entry and its trace as JSON';

  @override
  String get usage =>
      'telescope:show <id> [--only=<filter>] [--url=<database url>]';

  /// the most rows of a trace; errors and slow spans always show
  static const int maxSpans = 200;

  /// the values of `--only`: the filters of the trace on the dashboard
  static final List<String> filters = <String>[
    for ((String, String) f in TraceExplorer.filters) f.$1,
  ];

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    String only = '';
    List<String> ids = <String>[];
    for (String arg in args) {
      if (arg.startsWith('--only=')) {
        only = arg.substring(7);
        if (!filters.contains(only)) {
          throw ArgumentError(
            'Unknown filter "$only". Filters: ${filters.join(', ')}',
          );
        }
      } else if (arg.startsWith('-')) {
        throw ArgumentError('Unknown option "$arg". Usage: dox $usage');
      } else {
        ids.add(arg);
      }
    }
    if (ids.length != 1) throw ArgumentError('Usage: dox $usage');
    StoredEntry? entry = await store.find(ids.single);
    if (entry == null) {
      throw ArgumentError('No Telescope entry has the id "${ids.single}".');
    }
    String? hash = entry.familyHash;
    var (List<StoredEntry> batch, int batchTotal) = await store.batchOf(entry);
    _TelescopeReadCommand._print(<String, Object?>{
      'entry': <String, Object?>{
        ..._TelescopeReadCommand._brief(entry),
        'time': entry.createdAt?.toIso8601String(),
        'tags': await store.tagsOf(entry.uuid),
        if (hash != null && entry.type == EntryType.exception)
          'occurrences': (await store.familyCounts(<String>[hash]))[hash],
        'content': entry.content,
      },
      // an entry alone has no trace, as on the dashboard
      if (batch.length > 1) 'trace': _trace(batch, batchTotal, only),
    });
  }

  /// [only] filters the spans; the totals are of the whole trace
  static Map<String, Object?> _trace(
    List<StoredEntry> batch,
    int batchTotal,
    String only,
  ) {
    List<TimelineItem> items = <TimelineItem>[
      for (StoredEntry e in batch) TimelineItem.of(e),
    ]..sort((TimelineItem a, TimelineItem b) => a.startUs.compareTo(b.startUs));
    TimelineItem? root = TimelineLayout.rootOf(items);
    TimelineLayout layout = TimelineLayout.of(items, root);
    TraceTotals totals = TraceTotals.of(items, root, layout);
    List<TraceRow> rows = <TraceRow>[
      for (TraceRow r in TraceExplorer.group(<TimelineItem>[
        for (TimelineItem i in items)
          if (!identical(i, root)) i,
      ]))
        if (r.items.any((TimelineItem i) => TraceExplorer.matches(i, only))) r,
    ];
    List<Map<String, Object?>> spans = <Map<String, Object?>>[];
    for (int n = 0; n < rows.length; n++) {
      Map<String, Object?> span = _span(rows[n], layout);
      if (n < maxSpans || span['error'] == true || span['slow'] == true) {
        spans.add(span);
      }
    }
    num Function(int) ms = _TelescopeReadCommand._ms;
    StoredEntry? slowest = totals.slowest?.entry;
    return <String, Object?>{
      if (root != null) 'root': _TelescopeReadCommand._brief(root.entry),
      // with no span that has a duration there is no time to show
      if (root != null || slowest != null) ...<String, Object?>{
        'total_ms': ms(totals.totalUs),
        'time_ms': <String, num>{
          for (MapEntry<String, int> e in totals.busyUs.entries)
            e.key: ms(e.value),
          'app': ms(totals.appUs),
        },
      },
      'queries': totals.queries,
      'errors': totals.errors,
      if (slowest != null) 'slowest': _TelescopeReadCommand._brief(slowest),
      // the totals cover only the entries that were read
      if (batchTotal > batch.length) ...<String, int>{
        'entries_read': batch.length,
        'entries_total': batchTotal,
      },
      if (spans.length < rows.length)
        'spans_left_out': rows.length - spans.length,
      'spans': spans,
    };
  }

  /// one row of the trace; the runs of the same query are one row with a
  /// `count` and the summed time. Its `id` is the first run with an
  /// error, else the first slow run, else the first run.
  static Map<String, Object?> _span(TraceRow row, TimelineLayout layout) {
    StoredEntry shown = row.first.entry;
    for (bool Function(StoredEntry) test in <bool Function(StoredEntry)>[
      TraceExplorer.isSlow,
      TraceExplorer.isError,
    ]) {
      for (TimelineItem i in row.items) {
        if (!test(i.entry)) continue;
        shown = i.entry;
        break;
      }
    }
    return <String, Object?>{
      ..._TelescopeReadCommand._brief(shown),
      'start_ms': _TelescopeReadCommand._ms(layout.spot(row.first).offsetUs),
      if (row.isGroup) ...<String, Object?>{
        'count': row.items.length,
        'duration_ms': _TelescopeReadCommand._ms(row.totalUs),
      },
    };
  }
}

/// `dox replay <id>`: send a recorded request again, to the app that
/// runs on this machine, and print the old and the new answer as JSON.
class ReplayCommand extends _TelescopeReadCommand {
  ReplayCommand({super.driver});

  @override
  String get name => 'replay';

  @override
  String get description => 'Send a request that Telescope recorded again';

  @override
  String get usage =>
      'replay <id> [--base=<address>] [--header="<name>: <value>"] '
      '[--set="<field>=<value>"] [--without-hidden] [--timeout=30] '
      '[--url=<database url>]';

  @override
  Future<void> work(TelescopeStore store, List<String> args) async {
    List<String> ids = <String>[];
    Map<String, String> headers = <String, String>{};
    Map<String, String> values = <String, String>{};
    bool withoutHidden = false;
    int timeout = 30;
    Uri? base;
    for (String arg in args) {
      if (arg == '--without-hidden') {
        withoutHidden = true;
      } else if (arg.startsWith('--base=')) {
        base = _base(arg.substring(7));
      } else if (arg.startsWith('--header=')) {
        var (String name, String value) = _pair(arg.substring(9), ':');
        headers[name.toLowerCase()] = value.trim();
      } else if (arg.startsWith('--set=')) {
        var (String name, String value) = _pair(arg.substring(6), '=');
        values[name] = value;
      } else if (arg.startsWith('--timeout=')) {
        timeout = int.tryParse(arg.substring(10)) ?? 0;
        if (timeout < 1) {
          throw ArgumentError('--timeout is a number of seconds, 1 or more.');
        }
      } else if (arg.startsWith('-')) {
        // not the value: it can be a secret
        throw ArgumentError(
          'Unknown option "${arg.split(RegExp('[=: ]')).first}". Usage: dox $usage',
        );
      } else {
        ids.add(arg);
      }
    }
    if (ids.length != 1) throw ArgumentError('Usage: dox $usage');
    StoredEntry? entry = await store.find(ids.single);
    if (entry == null) {
      throw ArgumentError('No Telescope entry has the id "${ids.single}".');
    }
    if (entry.type != EntryType.request) {
      throw ArgumentError(
        'The entry "${ids.single}" is not a request. Find the id of a request '
        'with `dox telescope:list requests`.',
      );
    }
    Map<String, Object?> content = entry.content;
    RequestReplay replay = RequestReplay.of(
      content,
      headers: headers,
      values: values,
      withoutHidden: withoutHidden,
    );
    // the recorded host is for the routes of a domain. Another server
    // gets its own name.
    if (base != null && !headers.containsKey('host')) {
      replay.headers.remove('host');
    }
    Uri to = base ?? Uri.parse('http://localhost:${_port()}');
    ReplayAnswer answer;
    try {
      answer = await replay.send(to, timeout: Duration(seconds: timeout));
    } on TimeoutException {
      throw ArgumentError('$to gave no full answer in $timeout seconds.');
    } on IOException catch (error) {
      // the text of an HttpException has the URL, with the given secrets
      String why = error is HttpException ? error.message : '$error';
      throw ArgumentError(
        'The request to $to failed: $why\n'
        'Make sure that the app runs, or give its address with --base.',
      );
    } on FormatException {
      // its message has the value, which can be a secret
      throw ArgumentError(
        'The request can not be sent: a header has a name or a value that '
        'HTTP does not allow.',
      );
    }
    _TelescopeReadCommand._print(<String, Object?>{
      'request': <String, Object?>{
        'method': replay.method,
        'base': '$to',
        // as recorded: with no secret that --set gave
        'uri': content['uri'],
      },
      'recorded': <String, Object?>{
        'status': content['status'],
        'duration_ms': content['duration'],
      },
      'replay': <String, Object?>{
        'status': answer.status,
        'duration_ms': _TelescopeReadCommand._ms(answer.time.inMicroseconds),
        if (answer.location != null) 'location': answer.location,
        'body': answer.body,
      },
      'same_status': answer.status == content['status'],
    });
  }

  static (String, String) _pair(String text, String separator) {
    int at = text.indexOf(separator);
    if (at < 1) {
      throw ArgumentError(
        'Use --header="<name>: <value>" and --set="<field>=<value>".',
      );
    }
    return (text.substring(0, at).trim(), text.substring(at + 1));
  }

  static Uri _base(String text) {
    Uri? uri = Uri.tryParse(text);
    if (uri == null ||
        !(uri.isScheme('http') || uri.isScheme('https')) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw ArgumentError('--base is an address like http://localhost:3000.');
    }
    return uri;
  }

  /// the port of the app: `APP_PORT`, `PORT`, else the default of dox_core
  static int _port() =>
      int.tryParse(Env.get<String>('APP_PORT')) ??
      int.tryParse(Env.get<String>('PORT')) ??
      3000;
}
