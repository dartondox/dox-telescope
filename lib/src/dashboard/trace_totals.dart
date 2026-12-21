import '../entry.dart';
import 'timeline.dart';
import 'trace_view.dart';

/// The numbers of a trace, for the dashboard and for
/// `dox telescope:show`. No HTML.
class TraceTotals {
  /// [items] are all the entries of the batch, [root] is one of them or
  /// null
  factory TraceTotals.of(
    List<TimelineItem> items,
    TimelineItem? root,
    TimelineLayout layout,
  ) {
    int total = root?.durationUs ?? layout.totalUs;
    int queries = 0;
    TimelineItem? slowest;
    Map<String, List<(int, int)>> spans = <String, List<(int, int)>>{
      for (String k in kinds) k: <(int, int)>[],
    };
    Map<String, int> summed = <String, int>{for (String k in kinds) k: 0};
    List<(int, int)> everything = <(int, int)>[];
    for (TimelineItem i in items) {
      if (identical(i, root)) continue;
      if (i.entry.type == EntryType.query) queries++;
      if (!i.isBar) continue;
      if (slowest == null || i.durationUs! > slowest.durationUs!) slowest = i;
      (int, int) span = (
        (i.startUs - layout.startUs).clamp(0, layout.totalUs),
        (i.startUs - layout.startUs + i.durationUs!).clamp(0, layout.totalUs),
      );
      everything.add(span);
      String? k = switch (i.entry.type) {
        EntryType.query => 'query',
        EntryType.httpClient => 'http',
        EntryType.redis => 'redis',
        _ => null,
      };
      if (k != null) {
        spans[k]!.add(span);
        summed[k] = summed[k]! + i.durationUs!;
      }
    }
    int app = total - TraceExplorer.busyUs(everything);
    return TraceTotals._(
      totalUs: total,
      appUs: app < 0 ? 0 : app,
      spans: items.length,
      queries: queries,
      errors: items
          .where((TimelineItem i) => TraceExplorer.isError(i.entry))
          .length,
      busyUs: <String, int>{
        for (MapEntry<String, List<(int, int)>> e in spans.entries)
          e.key: TraceExplorer.busyUs(e.value),
      },
      summedUs: summed,
      slowest: slowest,
    );
  }

  const TraceTotals._({
    required this.totalUs,
    required this.appUs,
    required this.spans,
    required this.queries,
    required this.errors,
    required this.busyUs,
    required this.summedUs,
    required this.slowest,
  });

  /// the keys of [busyUs] and [summedUs]
  static const List<String> kinds = <String>['query', 'http', 'redis'];

  final int totalUs;

  /// the time that no span covers
  final int appUs;

  /// the entries, with the root
  final int spans;
  final int queries;
  final int errors;

  /// the time of each kind; spans that ran at the same time count once
  final Map<String, int> busyUs;

  /// the time of each kind, each span in full
  final Map<String, int> summedUs;

  /// the longest span under the root
  final TimelineItem? slowest;
}
