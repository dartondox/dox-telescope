import 'dart:convert';

import 'package:dox_orm/dox_orm.dart';

import 'entry.dart';
import 'telescope.dart';
import 'telescope_tables.dart';

/// One stored entry, as the dashboard reads it.
class StoredEntry {
  StoredEntry(Map<String, dynamic> row)
    : sequence = int.parse('${row['sequence']}'),
      uuid = '${row['uuid']}',
      batchId = '${row['batch_id']}',
      familyHash = row['family_hash'] as String?,
      type = EntryType.fromSlug('${row['type']}'),
      content = _decode(row['content']),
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

  static Map<String, Object?> _decode(Object? text) {
    try {
      Object? value = const JsonDecoder().convert('$text');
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
    JsonEncoder encoder = const JsonEncoder();
    // ponytail: chunks of 200 rows stay under the bind limits of every
    // driver (SQLite 32766 values, 6 columns a row)
    for (int i = 0; i < entries.length; i += 200) {
      if (stopped) return;
      List<IncomingEntry> part = entries.sublist(
        i,
        i + 200 > entries.length ? entries.length : i + 200,
      );
      await table(TelescopeTables.entries).insertMany(<Map<String, dynamic>>[
        for (IncomingEntry e in part)
          <String, dynamic>{
            'uuid': e.uuid,
            'batch_id': e.batchId,
            'family_hash': e.familyHash,
            'type': e.type.slug,
            'content': stateOf(e).json ?? encoder.convert(e.content),
            'created_at': e.createdAt,
          },
      ]);
      List<Map<String, dynamic>> tagRows = <Map<String, dynamic>>[
        for (IncomingEntry e in part)
          for (String tag in e.tags.toSet())
            <String, dynamic>{'entry_uuid': e.uuid, 'tag': _tag(tag)},
      ];
      if (tagRows.isNotEmpty) {
        await table(TelescopeTables.tags).insertMany(tagRows);
      }
    }
  });

  /// a tag fits its column
  static String _tag(String tag) =>
      tag.length > 255 ? tag.substring(0, 255) : tag;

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
          <String, dynamic>{'tag': _tag(tag)},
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
  /// the entries that have it.
  Future<List<StoredEntry>> list(
    EntryType type, {
    String? tag,
    int page = 1,
    int perPage = 50,
  }) => _own(() async {
    QueryBuilder<Map<String, dynamic>> q = table(TelescopeTables.entries)
        .where('type', type.slug);
    if (tag != null && tag.isNotEmpty) {
      q = q.whereRaw(
        'uuid IN (SELECT entry_uuid FROM ${TelescopeTables.tags} '
        'WHERE tag = @tag)',
        <String, dynamic>{'tag': tag},
      );
    }
    List<Map<String, dynamic>> rows = await q
        .orderBy('sequence', 'desc')
        .offset((page - 1) * perPage)
        .limit(perPage)
        .get();
    return rows.map(StoredEntry.new).toList();
  });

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
}
