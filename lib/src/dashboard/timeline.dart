import '../entry.dart';
import '../store.dart';

/// One entry on the timeline, in microseconds.
class TimelineItem {
  const TimelineItem({
    required this.entry,
    required this.startUs,
    this.durationUs,
    this.exact = true,
  });

  /// [entry] with its stored times; an old row without them uses its
  /// `created_at` and is a marker
  factory TimelineItem.of(StoredEntry entry) {
    Object? start = entry.content['start_us'];
    Object? duration = entry.content['duration_us'];
    if (start is num) {
      return TimelineItem(
        entry: entry,
        startUs: start.toInt(),
        durationUs: duration is num ? duration.toInt() : null,
      );
    }
    return TimelineItem(
      entry: entry,
      startUs: entry.createdAt?.microsecondsSinceEpoch ?? 0,
      exact: false,
    );
  }

  final StoredEntry entry;

  /// the start, microseconds since the epoch
  final int startUs;

  /// null for a point in time (a marker)
  final int? durationUs;

  /// false for an old row: its time is when it was recorded
  final bool exact;

  // ponytail: no span ids yet, every row sits under the root; a
  // parentUuid here would let rows nest later
  bool get isBar => durationUs != null;
}

/// The place of one row on the track, in percent of the track.
class TimelineSpot {
  const TimelineSpot(this.left, this.width, this.offsetUs);

  /// from the left edge of the track, 0 to 100
  final double left;

  /// 0 for a marker; at least [TimelineLayout.minWidth] for a bar
  final double width;

  /// the start, from the start of the root (clamped to the root)
  final int offsetUs;
}

/// The maths of the timeline: the root span, the place of each row, the
/// ticks of the axis. No HTML.
class TimelineLayout {
  TimelineLayout(this.startUs, int totalUs)
    : totalUs = totalUs < 1 ? 1 : totalUs;

  /// the root (request, job or task) of [items], or null
  static TimelineItem? rootOf(List<TimelineItem> items) {
    for (TimelineItem i in items) {
      EntryType? t = i.entry.type;
      if (i.isBar &&
          (t == EntryType.request ||
              t == EntryType.schedule ||
              t == EntryType.job)) {
        return i;
      }
    }
    return null;
  }

  /// the span of the root, or of all the items when there is no root
  factory TimelineLayout.of(List<TimelineItem> items, TimelineItem? root) {
    if (root != null) return TimelineLayout(root.startUs, root.durationUs!);
    if (items.isEmpty) return TimelineLayout(0, 1);
    int first = items.first.startUs;
    int last = first;
    for (TimelineItem i in items) {
      if (i.startUs < first) first = i.startUs;
      int end = i.startUs + (i.durationUs ?? 0);
      if (end > last) last = end;
    }
    return TimelineLayout(first, last - first);
  }

  /// the smallest width of a bar, in percent, so a short one shows
  static const double minWidth = 0.4;

  final int startUs;

  /// the length of the track, at least 1
  final int totalUs;

  /// the place of [item]; a start before the root or an end after it
  /// (clock rounding) is clamped to the track
  TimelineSpot spot(TimelineItem item) {
    int offset = (item.startUs - startUs).clamp(0, totalUs);
    double left = offset * 100 / totalUs;
    int? duration = item.durationUs;
    if (duration == null) return TimelineSpot(left, 0, offset);
    int end = (item.startUs - startUs + duration).clamp(offset, totalUs);
    double width = (end - offset) * 100 / totalUs;
    if (width < minWidth) {
      width = minWidth;
      if (left + width > 100) left = 100 - width;
    }
    return TimelineSpot(left, width, offset);
  }

  /// the ticks of the axis: 0, round steps, and the total when it is not
  /// too close to the last step. Microseconds.
  List<int> ticks({int most = 5}) {
    double raw = totalUs / most;
    double magnitude = 1;
    while (magnitude * 10 <= raw) {
      magnitude *= 10;
    }
    double step = magnitude;
    for (double f in <double>[1, 2, 5, 10]) {
      if (magnitude * f >= raw) {
        step = magnitude * f;
        break;
      }
    }
    int s = step.round() < 1 ? 1 : step.round();
    List<int> out = <int>[];
    for (int t = 0; t < totalUs; t += s) {
      out.add(t);
    }
    // the total, unless the last step is too close to it to read
    if (out.length > 1 && totalUs - out.last < s * 0.6) out.removeLast();
    out.add(totalUs);
    if (out.first != 0) out.insert(0, 0);
    return out;
  }
}

/// A duration in microseconds as short text: `850 µs`, `12.4 ms`, `1.20 s`.
String durationText(int us) {
  if (us == 0) return '0';
  if (us < 1000) return '$us µs';
  double ms = us / 1000;
  if (ms < 10) return '${ms.toStringAsFixed(2)} ms';
  if (ms < 100) return '${ms.toStringAsFixed(1)} ms';
  if (ms < 1000) return '${ms.round()} ms';
  return '${(ms / 1000).toStringAsFixed(2)} s';
}
