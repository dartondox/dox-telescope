import '../entry.dart';

/// Small line icons, inline SVG (16 px, the colour of the text). No icon
/// font and no file: the page loads nothing else.
class Icons {
  static String _svg(String body) =>
      '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" '
      'stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" '
      'aria-hidden="true">$body</svg>';

  static final String search = _svg(
    '<circle cx="7" cy="7" r="4.5"/><path d="M10.5 10.5 14 14"/>',
  );
  static final String pause = _svg('<path d="M5.5 3.5v9M10.5 3.5v9"/>');
  static final String play = _svg('<path d="M5 3.5v9l7-4.5z"/>');
  static final String trash = _svg(
    '<path d="M3 4.5h10M6.5 4.5V3h3v1.5M4.5 4.5l.6 8.5h5.8l.6-8.5"/>',
  );
  static final String eye = _svg(
    '<path d="M1.5 8S4 3.5 8 3.5 14.5 8 14.5 8 12 12.5 8 12.5 1.5 8 1.5 8z"/>'
    '<circle cx="8" cy="8" r="2"/>',
  );
  static final String back = _svg('<path d="M9.5 3.5 5 8l4.5 4.5"/>');
  static final String next = _svg('<path d="M6.5 3.5 11 8l-4.5 4.5"/>');

  /// the icon of [type]
  static String of(EntryType type) => _svg(switch (type) {
    EntryType.request => '<path d="M2 8h12M8 2c2 2 2.5 4 2.5 6S10 12 8 14M8 2C6 4 5.5 6 5.5 8S6 12 8 14"/><circle cx="8" cy="8" r="6"/>',
    EntryType.httpClient =>
      '<path d="M3 11 13 5M9.5 4.5 13 5l-.5 3.5M6.5 11.5 3 11l.5-3.5"/>',
    EntryType.query => '<ellipse cx="8" cy="4" rx="5" ry="2"/><path d="M3 4v8c0 1.1 2.2 2 5 2s5-.9 5-2V4M3 8c0 1.1 2.2 2 5 2s5-.9 5-2"/>',
    EntryType.model => '<path d="M8 1.8 13.5 5v6L8 14.2 2.5 11V5z"/><path d="M2.5 5 8 8l5.5-3M8 8v6.2"/>',
    EntryType.cache => '<path d="M9 1.5 3.5 9H8l-1 5.5L12.5 7H8z"/>',
    EntryType.redis => '<path d="M2 5.5 8 3l6 2.5L8 8z"/><path d="M2 8.5 8 11l6-2.5M2 11.5 8 14l6-2.5"/>',
    EntryType.job => '<rect x="2.5" y="4.5" width="11" height="8.5" rx="1.5"/><path d="M5.5 4.5V3h5v1.5M2.5 8.5h11"/>',
    EntryType.batch => '<rect x="2" y="6" width="9" height="8" rx="1.5"/><path d="M5 6V3.5h9V11h-3"/>',
    EntryType.schedule =>
      '<circle cx="8" cy="8" r="6"/><path d="M8 4.5V8l2.5 1.5"/>',
    EntryType.exception =>
      '<path d="M8 2 14.5 13.5h-13z"/><path d="M8 6.5v3M8 11.5v.1"/>',
    EntryType.log => '<path d="M3 3.5h10M3 6.5h10M3 9.5h7M3 12.5h5"/>',
    EntryType.dump => '<path d="M5 3 2.5 8 5 13M11 3l2.5 5L11 13"/>',
    EntryType.event => '<path d="M4 13.5V3M4 3.5h8l-2 2.5 2 2.5H4"/>',
    EntryType.gate => '<rect x="3" y="7" width="10" height="7" rx="1.5"/><path d="M5.5 7V5a2.5 2.5 0 0 1 5 0v2"/>',
    EntryType.mail => '<rect x="2" y="3.5" width="12" height="9" rx="1.5"/><path d="m2.5 4.5 5.5 4.5 5.5-4.5"/>',
    EntryType.notification =>
      '<path d="M4 11.5V7a4 4 0 0 1 8 0v4.5l1 1.5H3z"/><path d="M6.5 14.5h3"/>',
    EntryType.view => '<rect x="2" y="2.5" width="12" height="11" rx="1.5"/><path d="M2 6h12M6 6v7.5"/>',
  });

  static final String monitor = _svg(
    '<circle cx="8" cy="8" r="6"/><circle cx="8" cy="8" r="2.5"/>',
  );

  /// the Dox mark: the hex with the D, in the brand gradient
  static String get system => _svg(
    '<rect x="2" y="3" width="12" height="8.5" rx="1.5"/><path d="M6 14h4M8 11.5V14"/>',
  );

  static String get sun => _svg(
    '<circle cx="8" cy="8" r="3"/><path d="M8 1.5v1.5M8 13v1.5M1.5 8H3M13 8h1.5M3.4 3.4l1 1M11.6 11.6l1 1M3.4 12.6l1-1M11.6 4.4l1-1"/>',
  );

  static String get moon =>
      _svg('<path d="M13.5 9.5A5.5 5.5 0 0 1 6.5 2.5a5.5 5.5 0 1 0 7 7z"/>');

  static const String logo =
      '<svg viewBox="0 0 256 256" aria-hidden="true"><defs>'
      '<linearGradient id="dox-g" x1="0" y1="0" x2="1" y2="1">'
      '<stop offset="0" stop-color="#5CC6FF"/>'
      '<stop offset="1" stop-color="#0A5FC2"/></linearGradient></defs>'
      '<path fill-rule="evenodd" fill="url(#dox-g)" d="M108.95 19.00 '
      'Q128.00 8.00 147.05 19.00 L212.87 57.00 Q231.92 68.00 231.92 '
      '90.00 L231.92 166.00 Q231.92 188.00 212.87 199.00 L147.05 237.00 '
      'Q128.00 248.00 108.95 237.00 L43.13 199.00 Q24.08 188.00 24.08 '
      '166.00 L24.08 90.00 Q24.08 68.00 43.13 57.00 Z M98 78 V178 H128 '
      'A50 50 0 0 0 128 78 Z"/></svg>';
}
