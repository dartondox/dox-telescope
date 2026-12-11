import 'dart:convert';
import 'dart:math';

/// The kind of an entry. Each kind has its own list page.
enum EntryType {
  request('requests', 'Requests'),
  command('commands', 'Commands'),
  schedule('schedule', 'Schedule'),
  job('jobs', 'Jobs'),
  batch('batches', 'Batches'),
  cache('cache', 'Cache'),
  dump('dumps', 'Dumps'),
  event('events', 'Events'),
  exception('exceptions', 'Exceptions'),
  gate('gates', 'Gates'),
  httpClient('client-requests', 'HTTP Client'),
  log('logs', 'Logs'),
  mail('mail', 'Mail'),
  model('models', 'Models'),
  notification('notifications', 'Notifications'),
  query('queries', 'Queries'),
  redis('redis', 'Redis'),
  view('views', 'Views');

  const EntryType(this.slug, this.title);

  /// the value in the `type` column and the path of its list page
  final String slug;

  /// the name on the dashboard
  final String title;

  /// the type of [slug], or null
  static EntryType? fromSlug(String slug) {
    for (EntryType type in values) {
      if (type.slug == slug) return type;
    }
    return null;
  }
}

/// An entry of a watcher of the app (or of a package), for
/// `Telescope.record`. Extend it with typed fields:
/// ```
/// class PaymentEntry extends TelescopeEntry {
///   PaymentEntry(this.orderId, this.cents);
///
///   final int orderId;
///   final int cents;
///
///   @override
///   EntryType get type => EntryType.event;
///
///   @override
///   List<String> get tags => <String>['order:$orderId'];
///
///   @override
///   Map<String, Object?> toJson() =>
///       <String, Object?>{'summary': 'payment $orderId', 'cents': cents};
/// }
///
/// Telescope.record(PaymentEntry(order.id, 1200));
/// ```
/// A `summary` field is the text of the row on the list page.
abstract class TelescopeEntry {
  const TelescopeEntry();

  /// the list page of the entry
  EntryType get type;

  /// the data that is stored, as JSON
  Map<String, Object?> toJson();

  /// search words, like `order:12`
  List<String> get tags => const <String>[];

  /// entries with the same hash are counted as one problem
  String? get familyHash => null;
}

/// One recorded thing, before it is stored. A watcher makes it and gives
/// it to `Telescope.record`.
class IncomingEntry {
  IncomingEntry(
    this.type,
    this.content, {
    List<String>? tags,
    this.familyHash,
    String? batchId,
    DateTime? createdAt,
  }) : tags = tags ?? <String>[],
       batchId = batchId ?? '',
       uuid = newId(),
       createdAt = createdAt ?? DateTime.now().toUtc();

  final EntryType type;

  /// The data of the entry. It is stored as JSON: use only strings,
  /// numbers, bools, null, and lists and maps of them.
  Map<String, Object?> content;

  /// Search words, like `status:500` or `slow`. Telescope adds the tags
  /// of `TelescopeConfig.tag` to it.
  final List<String> tags;

  /// Entries with the same hash are the same problem, eg. the same
  /// exception thrown at the same place. The dashboard counts them.
  final String? familyHash;

  /// The id of the request, job or command that made the entry. Set by
  /// `Telescope.record`.
  String batchId;

  final String uuid;
  final DateTime createdAt;

  /// the bytes of its stored JSON
  int size = 0;

  /// the stored JSON of [content], made once when it is recorded
  String? json;

  /// set when the tags of `TelescopeConfig.tag` are added
  bool tagged = false;

  /// set when the entry filter kept it already
  bool filtered = false;

  /// true for an entry that is kept also when the filter of production
  /// keeps only problems: an exception, a failed job, a slow query or a
  /// 5xx answer
  bool get isProblem =>
      type == EntryType.exception ||
      tags.contains('failed') ||
      tags.contains('slow') ||
      tags.any((String t) => t.startsWith('status:5'));

  /// a random id of 32 hex characters
  static String newId() {
    StringBuffer out = StringBuffer();
    for (int i = 0; i < 4; i++) {
      out.write(_random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'));
    }
    return out.toString();
  }

  static final Random _random = Random.secure();

  /// a short hash of [text] (FNV-1a, 64 bit), for [familyHash]
  static String hash(String text) {
    // two 32 bit halves: a 64 bit multiply overflows on the web
    int h1 = 0x811c9dc5, h2 = 0x01000193;
    for (int unit in utf8.encode(text)) {
      h1 = ((h1 ^ unit) * 0x01000193) & 0xffffffff;
      h2 = ((h2 ^ unit) * 0x0100019d) & 0xffffffff;
    }
    return h1.toRadixString(16).padLeft(8, '0') +
        h2.toRadixString(16).padLeft(8, '0');
  }
}
