/// Reads a place's opening hours, as Google writes them ("Monday: 9:00 AM – 10:00 PM"), into what matters when
/// deciding whether to go: open or closed right now, and until or from when.
library;

const _days = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

enum OpenKind { open, closingSoon, openingSoon, closed, unknown }

/// What the hours say about now. [lead] is the coloured word ("Open", "Closed", "Closes soon") and [rest] the
/// detail after it ("until 10 pm"). With [OpenKind.unknown] there is no lead: [rest] is just today's hours.
class OpenState {
  final OpenKind kind;
  final String lead;
  final String rest;
  const OpenState(this.kind, this.lead, [this.rest = '']);

  /// Reads as one phrase: "Open until 10 pm", "Closed until 9 am tomorrow", "Closes soon at 10 pm".
  @override
  String toString() => [lead, rest].where((s) => s.isNotEmpty).join(' ');
}

String _plain(String s) =>
    s.replaceAll(RegExp('[   ]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

/// The open spans of each weekday (0 = Monday), in minutes from that day's midnight. An end past 1440 runs into
/// the next morning. An empty list means closed all day; a missing day means its line couldn't be read.
Map<int, List<(int, int)>> readHours(List<String> lines) {
  final out = <int, List<(int, int)>>{};
  for (final raw in lines) {
    final m = RegExp(r'^([A-Za-z]+): (.+)$').firstMatch(_plain(raw));
    if (m == null) continue;
    final day = _days.indexOf(m.group(1)!);
    if (day < 0) continue;
    final body = m.group(2)!.toLowerCase();
    if (body == 'closed') {
      out[day] = [];
      continue;
    }
    if (body.contains('24 hours')) {
      out[day] = [(0, 1440)];
      continue;
    }
    final spans = <(int, int)>[];
    for (final part in body.split(',')) {
      // a hyphen, or the en or em dash Google puts between times
      final ends = part.split(RegExp('\\s*[\u2013\u2014-]\\s*'));
      final span = ends.length == 2 ? _span(ends[0], ends[1]) : null;
      if (span == null) {
        spans.clear();
        break;
      }
      spans.add(span);
    }
    if (spans.isNotEmpty) out[day] = spans..sort((a, b) => a.$1 - b.$1);
  }
  return out;
}

final _time = RegExp(r'^(\d{1,2})(?:[:.](\d{2}))?\s*(?:([ap])\.?\s*m\.?)?$');

/// Hour, minute, and whether it said PM (null when it said neither AM nor PM).
(int, int, bool?)? _clock(String s) {
  final m = _time.firstMatch(s.trim().toLowerCase());
  if (m == null) return null;
  final h = int.parse(m.group(1)!), min = int.parse(m.group(2) ?? '0');
  final half = m.group(3);
  if (min > 59) return null;
  if (half != null) return h < 1 || h > 12 ? null : (h, min, half == 'p');
  // without AM or PM it must look like a clock ("9:30", "21:00"), not a bare number
  return m.group(2) == null || h > 24 ? null : (h, min, null);
}

int _at(int h, int min, bool pm) => (h % 12 + (pm ? 12 : 0)) * 60 + min;

(int, int)? _span(String a, String b) {
  final x = _clock(a), y = _clock(b);
  if (x == null || y == null) return null;
  int start, end;
  if (x.$3 != null && y.$3 != null) {
    start = _at(x.$1, x.$2, x.$3!);
    end = _at(y.$1, y.$2, y.$3!);
  } else if (x.$3 == null && y.$3 == null) {
    start = x.$1 * 60 + x.$2; // a 24-hour clock
    end = y.$1 * 60 + y.$2;
  } else if (x.$3 == null) {
    // "12:00 – 3:00 PM": the start shares the end's half of the day, unless that puts it after the end
    // ("11:00 – 1:00 PM" starts in the morning)
    end = _at(y.$1, y.$2, y.$3!);
    if (x.$1 > 12) {
      start = x.$1 * 60 + x.$2;
    } else {
      start = _at(x.$1, x.$2, y.$3!);
      if (start > end) start = _at(x.$1, x.$2, !y.$3!);
    }
  } else {
    start = _at(x.$1, x.$2, x.$3!);
    end = y.$1 > 12 ? y.$1 * 60 + y.$2 : _at(y.$1, y.$2, x.$3!);
    if (end <= start && y.$1 <= 12) end = _at(y.$1, y.$2, !x.$3!);
  }
  if (end <= start)
    end +=
        1440; // runs past midnight ("6 PM – 2 AM"); "12:00 AM" at the end means midnight
  return (start, end);
}

/// "9 am", "10:30 pm", "noon", "midnight".
String clockText(int minutes) {
  final m = minutes % 1440;
  if (m == 0) return 'midnight';
  if (m == 720) return 'noon';
  final h = m ~/ 60, min = m % 60;
  final h12 = h % 12 == 0 ? 12 : h % 12;
  final mm = min == 0 ? '' : ':${min.toString().padLeft(2, '0')}';
  return '$h12$mm ${h < 12 ? 'am' : 'pm'}';
}

String _spanText((int, int) s) => s == (0, 1440)
    ? 'open 24 hours'
    : '${clockText(s.$1)} – ${clockText(s.$2)}';

/// What to say about the hours at [now]. When the place may be in another time zone ([local] false) it says only
/// what today's hours are, never whether it's open: the phone's clock isn't the place's.
OpenState? openState(List<String> lines, DateTime now, {bool local = true}) {
  final week = readHours(lines);
  if (week.isEmpty) return null;
  final today = now.weekday - 1;
  final spans = week[today];
  if (!local) {
    if (spans == null) return null;
    if (spans.isEmpty)
      return const OpenState(OpenKind.unknown, '', 'Closed today');
    final text = spans.map(_spanText).join(', ');
    return OpenState(
      OpenKind.unknown,
      '',
      '${text[0].toUpperCase()}${text.substring(1)} today',
    );
  }
  final t = now.hour * 60 + now.minute;
  // still open from last night?
  for (final s in week[(today + 6) % 7] ?? const <(int, int)>[]) {
    if (s.$2 > 1440 && t < s.$2 - 1440) return _openUntil(s.$2 - 1440, t);
  }
  if (spans == null) return null;
  for (final s in spans) {
    if (s.$1 <= t && t < s.$2) {
      final tomorrow = week[(today + 1) % 7];
      if (s == (0, 1440) && tomorrow != null && tomorrow.isNotEmpty) {
        if (tomorrow.first.$1 == 0) {
          return const OpenState(OpenKind.open, 'Open', '24 hours');
        }
      }
      return _openUntil(s.$2, t);
    }
  }
  for (final s in spans) {
    if (s.$1 > t) {
      return s.$1 - t <= 60
          ? OpenState(
              OpenKind.openingSoon,
              'Opens soon',
              'at ${clockText(s.$1)}',
            )
          : OpenState(OpenKind.closed, 'Closed', 'until ${clockText(s.$1)}');
    }
  }
  for (var ahead = 1; ahead < 7; ahead++) {
    final next = week[(today + ahead) % 7];
    if (next == null) break; // a day we couldn't read: don't guess past it
    if (next.isEmpty) continue;
    final time = clockText(next.first.$1);
    return OpenState(
      OpenKind.closed,
      'Closed',
      ahead == 1
          ? 'until $time tomorrow'
          : 'until ${_days[(today + ahead) % 7].substring(0, 3)} $time',
    );
  }
  return const OpenState(OpenKind.closed, 'Closed today');
}

OpenState _openUntil(int end, int t) => end - t <= 60
    ? OpenState(OpenKind.closingSoon, 'Closes soon', 'at ${clockText(end)}')
    : OpenState(OpenKind.open, 'Open', 'until ${clockText(end)}');

/// The week's lines for showing in full ("Monday", "9:00 AM – 10:00 PM"), Monday first, with today's index; null
/// when they aren't lines by weekday (then show them as they are).
(List<(String, String)>, int)? weekLines(List<String> lines, DateTime now) {
  final rows = <(String, String)>[];
  for (final raw in lines) {
    final line = _plain(raw);
    final i = line.indexOf(': ');
    if (i < 0 || !_days.contains(line.substring(0, i))) return null;
    rows.add((line.substring(0, i), line.substring(i + 2)));
  }
  if (rows.isEmpty) return null;
  return (rows, rows.indexWhere((r) => r.$1 == _days[now.weekday - 1]));
}
