import 'dart:convert';
import 'dart:math';

/// The kind of an entry. Each kind has its own list page.
enum EntryType {
  request('requests', 'Requests'),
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

/// One recorded thing, before it is stored. `TelescopeConfig.filter`,
/// `filterBatch` and `tag` get it. Telescope makes it from a watcher or
/// from a `TelescopeEntry`.
class IncomingEntry {
  IncomingEntry(
    this.type,
    Map<String, Object?> content, {
    List<String>? tags,
    this.familyHash,
    String? batchId,
    DateTime? createdAt,
    Map<String, Object?>? times,
  }) : _state = EntryState(content),
       times = times ?? const <String, Object?>{},
       tags = tags ?? <String>[],
       batchId = batchId ?? '',
       uuid = newEntryId(),
       createdAt = createdAt ?? DateTime.now().toUtc();

  final EntryState _state;

  final EntryType type;

  /// the times of the timeline (`start_us`, `duration_us`). They are
  /// stored with the content, after its cut, so a cut never drops them.
  final Map<String, Object?> times;

  /// The data of the entry. A filter and a tagger get it before
  /// Telescope hides the secrets in it.
  Map<String, Object?> get content => _state.content;

  /// Search words, like `status:500` or `slow`. Telescope adds the tags
  /// of `TelescopeConfig.tag` to it.
  final List<String> tags;

  /// Entries with the same hash are the same problem, eg. the same
  /// exception thrown at the same place. The dashboard counts them.
  final String? familyHash;

  /// The id of the request, job or task that made the entry.
  final String batchId;

  final String uuid;
  final DateTime createdAt;

  /// true for an entry that is kept also when the filter of production
  /// keeps only problems: an exception, a failed job, a slow query or a
  /// 5xx answer
  bool get isProblem =>
      type == EntryType.exception ||
      tags.contains('failed') ||
      tags.contains('slow') ||
      tags.any((String t) => t.startsWith('status:5'));
}

/// The inner state of an [IncomingEntry]. Not exported.
class EntryState {
  EntryState(this.content);

  Map<String, Object?> content;

  /// about the bytes the entry keeps in memory
  int size = 0;

  /// the stored JSON, made once
  String? json;

  /// the values in lower case, for the word search (see `Shaper`)
  String? searchText;

  /// the tags of `TelescopeConfig.tag` are added
  bool tagged = false;

  /// the entry filter kept it already
  bool filtered = false;

  /// the part of [size] that the raw [content] takes, about. It goes when
  /// the entry is decided.
  int rawSize = 0;

  /// The filters are done: drop the raw content. Gives the bytes that
  /// are free now.
  int decided() {
    filtered = true;
    content = const <String, Object?>{};
    int freed = rawSize;
    size -= freed;
    rawSize = 0;
    return freed;
  }
}

/// the inner state of [entry]. Not exported.
EntryState stateOf(IncomingEntry entry) => entry._state;

final Random _random = Random.secure();

/// a random id of 32 hex characters. Not exported.
String newEntryId() {
  StringBuffer out = StringBuffer();
  for (int i = 0; i < 4; i++) {
    out.write(_random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'));
  }
  return out.toString();
}

/// a short hash of [text] (FNV-1a, two 32 bit halves), for a family
/// hash. Not exported.
String hashText(String text) {
  int h1 = 0x811c9dc5, h2 = 0x01000193;
  for (int unit in utf8.encode(text)) {
    h1 = ((h1 ^ unit) * 0x01000193) & 0xffffffff;
    h2 = ((h2 ^ unit) * 0x0100019d) & 0xffffffff;
  }
  return h1.toRadixString(16).padLeft(8, '0') +
      h2.toRadixString(16).padLeft(8, '0');
}
