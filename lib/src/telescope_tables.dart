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

  static Future<void> up(Schema schema) async {
    await schema.create(entries, (Table t) {
      t.id('sequence');
      t.string('uuid', 32).unique();
      t.string('batch_id', 32).index();
      t.string('family_hash', 32).nullable().index();
      t.string('type', 20);
      t.longText('content');
      t.dateTime('created_at').index();
      t.index(<String>['type', 'sequence']);
    });
    await schema.create(tags, (Table t) {
      t.string('entry_uuid', 32).index();
      t.string('tag');
      t.index(<String>['tag', 'entry_uuid']);
    });
    await schema.create(monitoring, (Table t) {
      t.string('tag').unique();
    });
  }

  static Future<void> down(Schema schema) async {
    for (String table in <String>[monitoring, tags, entries]) {
      await schema.dropIfExists(table);
    }
  }
}
