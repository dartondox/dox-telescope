import 'package:dox_orm/dox_orm.dart';

/// The tables of dox_telescope: `telescope_entries`,
/// `telescope_entries_tags` and `telescope_monitoring`.
/// `dox telescope:table` writes a migration that calls it:
/// ```
/// class CreateTelescopeTables extends Migration {
///   @override
///   Future<void> up(Schema schema) async {
///     await TelescopeTables.up(schema);
///   }
///
///   @override
///   Future<void> down(Schema schema) async {
///     await TelescopeTables.down(schema);
///   }
/// }
/// ```
/// Run the migration on the connection of `TelescopeConfig.connection`.
class TelescopeTables {
  static const String entries = 'telescope_entries';
  static const String tags = 'telescope_entries_tags';
  static const String monitoring = 'telescope_monitoring';

  /// On MySQL a text compare ignores case and accents by default; then
  /// `Auth:A` and `auth:a` would be one monitored tag, and the exact
  /// compare of Telescope would not find it. This collation makes the
  /// tags and ids exact. Postgres and SQLite ignore it.
  static const String _exact = 'utf8mb4_bin';

  static Future<void> up(Schema schema) async {
    await schema.create(entries, (Table t) {
      t.id('sequence');
      t.string('uuid', 32).unique().collation(_exact);
      t.string('batch_id', 32).index().collation(_exact);
      t.string('family_hash', 32).nullable().index().collation(_exact);
      t.string('type', 20);
      t.longText('content');
      // the times of the trace: microseconds since the epoch (start), and
      // microseconds (duration); null for an entry with no time
      t.bigInteger('start_us').nullable();
      t.bigInteger('duration_us').nullable();
      // the values of the content, in lower case, for the word search
      t.longText('search_text').nullable();
      t.dateTime('created_at').index();
      t.index(<String>['type', 'sequence']);
    });
    await schema.create(tags, (Table t) {
      t.string('entry_uuid', 32).index().collation(_exact);
      t.string('tag').collation(_exact);
      t.index(<String>['tag', 'entry_uuid']);
    });
    await schema.create(monitoring, (Table t) {
      t.string('tag').unique().collation(_exact);
    });
  }

  static Future<void> down(Schema schema) async {
    for (String table in <String>[monitoring, tags, entries]) {
      await schema.dropIfExists(table);
    }
  }
}
