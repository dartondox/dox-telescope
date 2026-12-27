import 'package:dox_convert/dox_convert.dart';
import 'package:dox_orm/dox_orm.dart';

import 'entry.dart';
import 'search_query.dart';
import 'shaper.dart';
import 'telescope.dart';
import 'telescope_tables.dart';

/// Some rows of a write could not be stored; the others were.
class TelescopeWriteError extends Error {
  TelescopeWriteError(this.dropped, this.first);

  final int dropped;
  final Object? first;

  @override
  String toString() => '$dropped entries could not be written: $first';
}

/// the length of the id columns (uuid, batch_id, family_hash)
const int idLength = 32;

/// the length of a tag column
const int tagLength = 255;

/// [id] as it fits its column: an id longer than it, or with a control
/// character or a lone surrogate (a text column refuses them), becomes a
/// hash of it (stable, so the entries of one batch stay together)
String fitId(String id) =>
    id.length <= idLength &&
        !id.codeUnits.any((int c) => c < 0x20 || c == 0x7f) &&
        Shaper.isSafe(id)
    ? id
    : hashText(id);

/// [tag] as it fits its column: no NUL (Postgres refuses it in text),
/// cut to its length, never in the middle of a character
String fitTag(String raw) {
  String tag = Shaper.safeText(
    raw.contains('\u0000') ? raw.replaceAll('\u0000', '') : raw,
  );
  if (tag.length <= tagLength) return tag;
  int end = tagLength;
  int last = tag.codeUnitAt(end - 1);
  // a high surrogate at the end: its pair would be cut
  if (last >= 0xD800 && last <= 0xDBFF) end--;
  return tag.substring(0, end);
}

/// One stored entry, as the dashboard reads it.
class StoredEntry {
  StoredEntry(Map<String, dynamic> row)
    : sequence = int.parse('${row['sequence']}'),
      uuid = '${row['uuid']}',
      batchId = '${row['batch_id']}',
      familyHash = row['family_hash'] as String?,
      type = EntryType.fromSlug('${row['type']}'),
      content = _decode(row['content']),
      startUs = _int(row['start_us']),
      durationUs = _int(row['duration_us']),
      createdAt = _time(row['created_at']);

  final int sequence;
  final String uuid;
  final String batchId;
  final String? familyHash;

  /// null for a type of a newer version of the package
  final EntryType? type;
  final Map<String, Object?> content;

  /// the time in UTC
  final DateTime? createdAt;

  /// the start, microseconds since the epoch; null for an entry with no
  /// time
  final int? startUs;

  /// the duration in microseconds; null for an entry with no duration
  final int? durationUs;

  /// a BIGINT as an int, whatever the driver gives (int, num or text)
  static int? _int(Object? value) => switch (value) {
    null => null,
    int v => v,
    num v => v.toInt(),
    _ => int.tryParse('$value'),
  };

  static Map<String, Object?> _decode(Object? stored) {
    try {
      // MariaDB keeps JSON in LONGTEXT: its driver gives it decoded
      Object? value = stored is Map
          ? stored
          : const JsonDecoder().convert('$stored');
      if (value is Map<String, Object?>) return value;
    } catch (_) {
      // a broken row shows as empty
    }
    return <String, Object?>{};
  }

  static DateTime? _time(Object? value) {
    if (value is DateTime) return value.toUtc();
    DateTime? time = DateTime.tryParse('$value');
    if (time == null) return null;
    // a value with no zone was written as UTC
    return time.isUtc
        ? time
        : DateTime.utc(
            time.year,
            time.month,
            time.day,
            time.hour,
            time.minute,
            time.second,
            time.millisecond,
          );
  }
}

/// The queries of dox_telescope. Each one runs in
/// `Telescope.withoutRecording`, so Telescope never records itself. Every
/// value is bound; every table and column name is a constant.
class TelescopeStore {
  TelescopeStore(this.connection);

  /// the dox_orm connection, null for the default
  final String? connection;

  /// Set when Telescope stops and its last write took too long: the
  /// chunked writes and prunes stop before their next query, so they do
  /// not open a pool that the app closed.
  bool stopped = false;

  /// the tag of the pause switch in the monitoring table
  // ponytail: the pause flag shares the monitoring table, so the schema
  // stays the three tables; a settings table if more switches come
  static const String pausedTag = '__telescope:paused';

  QueryBuilder<Map<String, dynamic>> table(String name) {
    QueryBuilder<Map<String, dynamic>> q = QueryBuilder.table(name);
    String? c = connection;
    return c == null ? q : q.withConnection(c);
  }

  Future<R> _own<R>(Future<R> Function() body) =>
      Telescope.withoutRecording(body);

  /// write [entries] and their tags
  Future<void> insert(List<IncomingEntry> entries) => _own(() async {
    if (entries.isEmpty) return;
    int dropped = 0;
    Object? firstError;
    // ponytail: chunks of 200 rows stay under the bind limits of every
    // driver (SQLite 32766 values, 6 columns a row)
    for (int i = 0; i < entries.length; i += 200) {
      if (stopped) return;
      List<IncomingEntry> part = entries.sublist(
        i,
        i + 200 > entries.length ? entries.length : i + 200,
      );
      try {
        await _insertRows(part);
      } catch (error) {
        // One bad row must not lose the chunk: once more, one by one. The
        // first row tells if that can help: when it fails too, with an
        // error of the database itself (no table, no connection, a
        // timeout), the others would fail the same way.
        for (int r = 0; r < part.length; r++) {
          if (stopped) return;
          try {
            await _insertRows(<IncomingEntry>[part[r]]);
          } catch (rowError) {
            dropped++;
            firstError ??= rowError;
            if (r == 0 && isDatabaseDown(rowError)) {
              dropped += part.length - 1;
              break;
            }
          }
        }
      }
    }
    if (dropped > 0) throw TelescopeWriteError(dropped, firstError);
  });

  /// the multi-row writes that ran, for tests
  int writes = 0;

  /// True for an error of the database itself (no table, no connection,
  /// a timeout), not of one row.
  static bool isDatabaseDown(Object error) {
    String text = '$error'.toLowerCase();
    return const <String>[
      'does not exist',
      "doesn't exist",
      'no such table',
      'connection',
      'connect',
      'timeout',
      'timed out',
      'refused',
      'closed',
      'broken pipe',
    ].any(text.contains);
  }

  /// the entries of [part] and their tags, in one transaction: a failed
  /// tag never leaves the entries without their tags
  Future<void> _insertRows(List<IncomingEntry> part) {
    writes++;
    return QueryBuilder.transaction(
      () => _insertRowsNow(part),
      connection: connection,
    );
  }

  Future<void> _insertRowsNow(List<IncomingEntry> part) async {
    await table(TelescopeTables.entries).insertMany(<Map<String, dynamic>>[
      for (IncomingEntry e in part)
        <String, dynamic>{
          'uuid': fitId(e.uuid),
          'batch_id': fitId(e.batchId),
          'family_hash': e.familyHash == null ? null : fitId(e.familyHash!),
          'type': e.type.slug,
          'content': stateOf(e).json ?? _shaped(e).$1,
          'start_us': e.times['start_us'],
          'duration_us': e.times['duration_us'],
          'search_text': searchTextOf(
            stateOf(e).searchText ?? _shaped(e).$2,
            e.tags,
          ),
          'created_at': e.createdAt.toUtc(),
        },
    ]);
    List<Map<String, dynamic>> tagRows = <Map<String, dynamic>>[
      for (IncomingEntry e in part)
        for (String tag in <String>{for (String t in e.tags) fitTag(t)})
          <String, dynamic>{'entry_uuid': fitId(e.uuid), 'tag': tag},
    ];
    if (tagRows.isNotEmpty) {
      await table(TelescopeTables.tags).insertMany(tagRows);
    }
  }

  /// [values] (the search text of the content) with the value of each
  /// tag: the part after the first colon (`500` of `status:500`), or the
  /// whole tag. The key of a tag is not a value, like a field name.
  static String searchTextOf(String values, List<String> tags) {
    if (tags.isEmpty) return values;
    StringBuffer out = StringBuffer(values);
    for (String tag in tags) {
      int colon = tag.indexOf(':');
      out
        ..write((colon < 0 ? tag : tag.substring(colon + 1)).toLowerCase())
        ..write('\n');
    }
    String text = out.toString();
    int max = Shaper.maxSearchText + 1024;
    return text.length <= max ? text : Shaper.safeText(text.substring(0, max));
  }

  /// the JSON and the search text of an entry that the recorder did not
  /// shape (a direct [insert]): shaped with no limit, so it is valid for
  /// every database
  static (String, String) _shaped(IncomingEntry e) {
    Shaper shaper = Shaper(
      hiddenFields: const <String>{},
      maxValueBytes: 1 << 30,
      maxEntryBytes: 1 << 30,
    );
    shaper.shape(e.content);
    return (shaper.json, shaper.searchText);
  }

  /// the monitored tags, and the pause switch
  Future<(bool, Set<String>)> state() => _own(() async {
    List<Map<String, dynamic>> rows = await table(TelescopeTables.monitoring)
        .select('tag')
        .get();
    Set<String> tags = <String>{
      for (Map<String, dynamic> r in rows) '${r['tag']}',
    };
    bool paused = tags.remove(pausedTag);
    return (paused, tags);
  });

  Future<void> setPaused(bool paused) => _own(() async {
    await table(TelescopeTables.monitoring).where('tag', pausedTag).delete();
    if (paused) {
      await table(TelescopeTables.monitoring)
          .insertOrIgnore(<Map<String, dynamic>>[
            <String, dynamic>{'tag': pausedTag},
          ]);
    }
  });

  Future<void> monitor(String tag) => _own(() async {
    await table(TelescopeTables.monitoring)
        .insertOrIgnore(<Map<String, dynamic>>[
          <String, dynamic>{'tag': fitTag(tag)},
        ]);
  });

  Future<void> unmonitor(String tag) => _own(() async {
    await table(TelescopeTables.monitoring).where('tag', tag).delete();
  });

  /// remove the entries made before [before], [chunk] rows a query
  Future<void> pruneBefore(DateTime before, {int chunk = 1000}) =>
      _own(() async {
        while (!stopped) {
          List<Map<String, dynamic>> rows = await table(TelescopeTables.entries)
              .select('sequence')
              .where('created_at', '<', before)
              .orderBy('sequence')
              .limit(chunk)
              .get();
          if (rows.isEmpty) return;
          await _deleteUpTo(int.parse('${rows.last['sequence']}'));
          if (rows.length < chunk) return;
        }
      });

  /// keep only the newest [max] entries, [chunk] rows a query
  Future<void> keepNewest(int max, {int chunk = 1000}) => _own(() async {
    List<Map<String, dynamic>> rows = await table(TelescopeTables.entries)
        .select('sequence')
        .orderBy('sequence', 'desc')
        .offset(max)
        .limit(1)
        .get();
    if (rows.isEmpty) return;
    int last = int.parse('${rows.first['sequence']}');
    while (!stopped) {
      List<Map<String, dynamic>> part = await table(TelescopeTables.entries)
          .select('sequence')
          .where('sequence', '<=', last)
          .orderBy('sequence')
          .limit(chunk)
          .get();
      if (part.isEmpty) return;
      await _deleteUpTo(int.parse('${part.last['sequence']}'));
      if (part.length < chunk) return;
    }
  });

  /// remove the entries up to the sequence [last], with their tags
  Future<void> _deleteUpTo(int last) async {
    await _deleteTags('sequence <= @last', <String, dynamic>{'last': last});
    await table(TelescopeTables.entries).where('sequence', '<=', last).delete();
  }

  /// remove the tags of the entries that match [where]
  Future<void> _deleteTags(String where, Map<String, dynamic> values) {
    return SqlQueryBuilder()
        .getDBDriver(connection)
        .execute(
          'DELETE FROM ${TelescopeTables.tags} WHERE entry_uuid IN '
          '(SELECT uuid FROM ${TelescopeTables.entries} WHERE $where)',
          substitutionValues: values,
        );
  }

  /// remove every entry
  Future<void> clear() => _own(() async {
    await table(TelescopeTables.tags).delete();
    await table(TelescopeTables.entries).delete();
  });

  /// the newest entries of [type], [perPage] a page. With [tag] only
  /// the entries that have it; with [query] (or the text [search], when
  /// there is no [query]) only the entries that match it.
  Future<List<StoredEntry>> list(
    EntryType type, {
    String? tag,
    String? search,
    SearchQuery? query,
    int page = 1,
    int perPage = 50,
  }) => _own(() async {
    List<Map<String, dynamic>> rows =
        await _filtered(type, tag, query ?? SearchQuery.parse(search))
            .orderBy('sequence', 'desc')
            .offset((page - 1) * perPage)
            .limit(perPage)
            .get();
    return rows.map(StoredEntry.new).toList();
  });

  /// how many entries [list] finds on all its pages
  Future<int> count(
    EntryType type, {
    String? tag,
    String? search,
    SearchQuery? query,
  }) => _own(() async {
    Map<String, dynamic>? row = await _filtered(
      type,
      tag,
      query ?? SearchQuery.parse(search),
    ).selectRaw('COUNT(*) AS total').first();
    return int.parse('${row?['total'] ?? 0}');
  });

  /// [text] as a LIKE pattern that matches it literally, with `%`
  /// around it unless [exact]
  static String likePattern(String text, {bool exact = false}) {
    String t = text
        .replaceAll('!', '!!')
        .replaceAll('%', '!%')
        .replaceAll('_', '!_');
    return exact ? t : '%$t%';
  }

  /// the content keys of a field key that the user types, by type;
  /// any other key is a content key itself
  static const Map<EntryType, Map<String, List<String>>> fieldAliases =
      <EntryType, Map<String, List<String>>>{
        EntryType.request: <String, List<String>>{
          'path': <String>['uri'],
          'url': <String>['uri'],
          'controller': <String>['controller_action'],
        },
        EntryType.exception: <String, List<String>>{
          'file': <String>['place'],
        },
        EntryType.cache: <String, List<String>>{
          'action': <String>['type'],
        },
        EntryType.model: <String, List<String>>{
          'id': <String>['key'],
        },
        EntryType.httpClient: <String, List<String>>{
          'path': <String>['url'],
        },
        EntryType.log: <String, List<String>>{
          'text': <String>['message'],
        },
      };

  late final Driver _driver = SqlQueryBuilder()
      .getDBDriver(connection)
      .getName();

  // ponytail: a scan of the content of all the entries of the type
  // (fine for a dev tool with pruned tables); add a search index or one
  // column per searched field if it gets slow
  QueryBuilder<Map<String, dynamic>> _filtered(
    EntryType type,
    String? tag,
    SearchQuery search,
  ) {
    QueryBuilder<Map<String, dynamic>> q = table(TelescopeTables.entries)
        .where('type', type.slug);
    if (tag != null && tag.isNotEmpty) {
      q = q.whereRaw(
        'uuid IN (SELECT entry_uuid FROM ${TelescopeTables.tags} '
        'WHERE tag = @tag)',
        <String, dynamic>{'tag': tag},
      );
    }
    List<SearchTerm> terms = search.terms;
    // Postgres: the field terms read one `jsonb` of each row, cast once
    // in a subquery (OFFSET 0 keeps it from being inlined)
    List<String> pgFields = <String>[];
    Map<String, dynamic> pgValues = <String, dynamic>{'pt': type.slug};
    for (int i = 0; i < terms.length; i++) {
      Map<String, dynamic> values = <String, dynamic>{};
      bool field = terms[i].key != null;
      String cond = field
          ? _fieldSql(type, terms[i], 's$i', values)
          : _wordSql(terms[i], 's$i', values);
      String test =
          '(CASE WHEN $cond THEN 1 ELSE 0 END) = ${terms[i].negate ? 0 : 1}';
      if (field && _driver == Driver.postgres) {
        pgFields.add(test);
        pgValues.addAll(values);
      } else {
        q = q.whereRaw(test, values);
      }
    }
    if (pgFields.isNotEmpty) {
      q = q.whereRaw(
        'uuid IN (SELECT uuid FROM (SELECT uuid, CAST(content AS jsonb) AS j '
        'FROM ${TelescopeTables.entries} WHERE type = @pt OFFSET 0) AS f '
        'WHERE ${pgFields.join(' AND ')})',
        pgValues,
      );
    }
    return q;
  }

  /// a plain word: a part of a value (`search_text`: the values of the
  /// content and of the tags, in lower case, no key names). The content
  /// is stored masked, so a search finds only what the pages show.
  String _wordSql(SearchTerm t, String n, Map<String, dynamic> values) {
    values['${n}a'] = likePattern(t.value.toLowerCase());
    return "(search_text LIKE @${n}a ESCAPE '!')";
  }

  /// [segments] as a JSON path for MySQL and SQLite: `$."a"."b"`. An
  /// all-digit part is an array index (`items.0.id` is
  /// `$."items"[0]."id"`), like Postgres reads it.
  static String jsonPath(List<String> segments) =>
      '\$${segments.map((String s) => _digits.hasMatch(s) ? '[$s]' : '."$s"').join()}';

  static final RegExp _digits = RegExp(r'^[0-9]+$');

  /// [segments] as a Postgres text array: each part quoted, so `null` is
  /// a key and not an SQL NULL
  static String pgPath(List<String> segments) =>
      '{${segments.map((String s) => '"$s"').join(',')}}';

  /// `key:value`: the tag `key:value` (or one that starts with it, for
  /// `key:value*`), or a content field `key` (or an alias of it) that
  /// has the value. A number matches whole, unless `*` ends the value;
  /// a text matches a part. The key is checked by [SearchQuery.validKey]
  /// and goes to SQL only as a bound JSON path.
  String _fieldSql(
    EntryType type,
    SearchTerm t,
    String n,
    Map<String, dynamic> values,
  ) {
    String key = t.key!;
    String value = t.value.toLowerCase();
    values['${n}t'] =
        '${likePattern('$key:$value'.toLowerCase(), exact: true)}${t.prefix ? '%' : ''}';
    String part = likePattern(value);
    String start = '${likePattern(value, exact: true)}%';
    List<String> parts = <String>[
      'uuid IN (SELECT entry_uuid FROM ${TelescopeTables.tags} '
          "WHERE LOWER(tag) LIKE @${n}t ESCAPE '!')",
    ];
    List<String> keys = fieldAliases[type]?[key] ?? <String>[key];
    for (int k = 0; k < keys.length; k++) {
      List<String> segments = keys[k].split('.');
      // each use of a path gets its own name
      int uses = 0;
      String bind(Object value) {
        String name = '$n${k}j${uses++}';
        values[name] = value;
        return '@$name';
      }

      String Function() text;
      String Function() isNumber;
      switch (_driver) {
        case Driver.postgres:
          String path = pgPath(segments);
          // `j`: the content cast once, in the subquery of [_filtered]
          text = () => 'j #>> CAST(${bind(path)} AS text[])';
          isNumber = () =>
              "jsonb_typeof(j #> CAST(${bind(path)} AS text[])) = 'number'";
        case Driver.mysql:
          String path = jsonPath(segments);
          text = () => 'JSON_UNQUOTE(JSON_EXTRACT(content, ${bind(path)}))';
          isNumber = () =>
              'JSON_TYPE(JSON_EXTRACT(content, ${bind(path)})) IN '
              "('INTEGER', 'UNSIGNED INTEGER', 'DOUBLE', 'DECIMAL')";
        case Driver.sqlite:
          String path = jsonPath(segments);
          // json_extract gives 1 and 0 for true and false
          text = () =>
              '(CASE json_type(content, ${bind(path)}) '
              "WHEN 'true' THEN 'true' WHEN 'false' THEN 'false' "
              'ELSE CAST(json_extract(content, ${bind(path)}) AS TEXT) END)';
          isNumber = () =>
              "json_type(content, ${bind(path)}) IN ('integer', 'real')";
      }
      String numberMatch = t.prefix
          ? "LOWER(${text()}) LIKE ${bind(start)} ESCAPE '!'"
          : 'LOWER(${text()}) = ${bind(value)}';
      parts.add(
        '(CASE WHEN ${isNumber()} THEN ($numberMatch) '
        // a text: any part of it, or its start with `*`
        'ELSE (LOWER(${text()}) LIKE ${bind(t.prefix ? start : part)} '
        "ESCAPE '!') END)",
      );
    }
    return '(${parts.join(' OR ')})';
  }

  Future<StoredEntry?> find(String uuid) => _own(() async {
    Map<String, dynamic>? row = await table(TelescopeTables.entries)
        .where('uuid', uuid)
        .first();
    return row == null ? null : StoredEntry(row);
  });

  /// every entry of [batchId], oldest first
  Future<List<StoredEntry>> batch(String batchId) => _own(() async {
    List<Map<String, dynamic>> rows = await table(TelescopeTables.entries)
        .where('batch_id', batchId)
        .orderBy('sequence')
        .limit(1000)
        .get();
    return rows.map(StoredEntry.new).toList();
  });

  /// the most entries of a batch that a page loads
  static const int batchCap = 1000;

  /// the most problems of each kind that are read past [batchCap]
  static const int problemCap = 100;

  static const String _tagged =
      'uuid IN (SELECT entry_uuid FROM ${TelescopeTables.tags} WHERE';

  /// the exceptions, the other errors of `TraceExplorer.isError` (by
  /// their tags) and the slow entries
  static const List<String> _problemKinds = <String>[
    "type = 'exceptions'",
    "($_tagged tag = 'failed') "
        "OR (type = 'logs' AND $_tagged tag IN ('error', 'danger'))) "
        "OR (type = 'client-requests' AND $_tagged "
        "tag LIKE 'status:4%' OR tag LIKE 'status:5%')))",
    "$_tagged tag = 'slow')",
  ];

  /// The entries of the batch of [entry] for its page: the first
  /// [cap] by sequence, plus the roots (request, job, task) and [entry]
  /// itself, which a big batch could push past the cap (the root is
  /// written last), and the first [problemCap] exceptions, other
  /// errors and slow entries after the cap. And the number of entries of the whole batch.
  Future<(List<StoredEntry>, int)> batchOf(
    StoredEntry entry, {
    int cap = batchCap,
  }) => _own(() async {
    String id = entry.batchId;
    List<Map<String, dynamic>> first = await table(TelescopeTables.entries)
        .where('batch_id', id)
        .orderBy('sequence')
        .limit(cap)
        .get();
    // the root: the request, the run of a job or the task; it has a
    // duration (a dispatched job, a `pending` entry, has none). The
    // longest first: the root spans its batch.
    List<Map<String, dynamic>> roots = await table(TelescopeTables.entries)
        .where('batch_id', id)
        .whereIn('type', <String>[
          EntryType.request.slug,
          EntryType.job.slug,
          EntryType.schedule.slug,
        ])
        .whereRaw('duration_us IS NOT NULL')
        .orderBy('duration_us', 'desc')
        .limit(5)
        .get();
    // the cap was reached: the problems after it are what the reader
    // looks for. Each kind has its own limit, so many slow queries do not
    // push out the exception, which is written near the end.
    List<Map<String, dynamic>> problems = <Map<String, dynamic>>[];
    if (first.length >= cap) {
      for (String kind in _problemKinds) {
        problems.addAll(
          await table(TelescopeTables.entries)
              .where('batch_id', id)
              .where('sequence', '>', first.last['sequence'])
              .whereRaw(kind)
              .orderBy('sequence')
              .limit(problemCap)
              .get(),
        );
      }
    }
    Map<String, dynamic>? row = await table(TelescopeTables.entries)
        .where('batch_id', id)
        .selectRaw('COUNT(*) AS total')
        .first();
    Map<String, StoredEntry> all = <String, StoredEntry>{
      for (Map<String, dynamic> r in <Map<String, dynamic>>[
        ...first,
        ...roots,
        ...problems,
      ])
        '${r['uuid']}': StoredEntry(r),
    };
    all.putIfAbsent(entry.uuid, () => entry);
    List<StoredEntry> out = all.values.toList()
      ..sort(
        (StoredEntry a, StoredEntry b) => a.sequence.compareTo(b.sequence),
      );
    int total = int.parse('${row?['total'] ?? out.length}');
    return (out, total < out.length ? out.length : total);
  });

  /// the tags of [uuid]
  Future<List<String>> tagsOf(String uuid) => _own(() async {
    List<Map<String, dynamic>> rows = await table(TelescopeTables.tags)
        .select('tag')
        .where('entry_uuid', uuid)
        .get();
    return <String>[for (Map<String, dynamic> r in rows) '${r['tag']}'];
  });

  /// how many entries have each of [hashes]
  Future<Map<String, int>> familyCounts(Iterable<String> hashes) =>
      _own(() async {
        Set<String> wanted = hashes.toSet();
        if (wanted.isEmpty) return <String, int>{};
        List<Map<String, dynamic>> rows = await table(TelescopeTables.entries)
            .selectRaw('family_hash, COUNT(*) AS total')
            .whereIn('family_hash', wanted.toList())
            .groupBy('family_hash')
            .get();
        return <String, int>{
          for (Map<String, dynamic> r in rows)
            '${r['family_hash']}': int.parse('${r['total']}'),
        };
      });

  /// how many entries each type has, by slug (for the dashboard menu)
  Future<Map<String, int>> typeCounts() => _own(() async {
    List<Map<String, dynamic>> rows = await table(TelescopeTables.entries)
        .selectRaw('type, COUNT(*) AS total')
        .groupBy('type')
        .get();
    return <String, int>{
      for (Map<String, dynamic> r in rows)
        '${r['type']}': int.parse('${r['total']}'),
    };
  });
}
