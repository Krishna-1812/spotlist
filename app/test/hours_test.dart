import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/hours.dart';

// Google's lines, with the narrow and thin spaces it really sends.
const week = [
  'Monday: 9:00 AM – 5:00 PM',
  'Tuesday: 12:00 – 3:00 PM, 7:00 – 11:00 PM',
  'Wednesday: 11:00 AM – 2:00 AM',
  'Thursday: Open 24 hours',
  'Friday: 11:00 – 1:00 PM',
  'Saturday: Closed',
  'Sunday: 12:00 – 2:00 AM',
];

// 2026-12-14 is a Monday.
DateTime at(int dayOffset, int h, [int m = 0]) =>
    DateTime(2026, 12, 14 + dayOffset, h, m);

String say(DateTime now, {bool local = true}) =>
    openState(week, now, local: local).toString();

void main() {
  test('reads spans, sharing AM and PM the way Google writes them', () {
    final w = readHours(week);
    expect(w[0], [(540, 1020)]);
    expect(w[1], [(720, 900), (1140, 1380)]); // 12:00 is noon here
    expect(w[2], [(660, 1560)]); // runs to 2 am
    expect(w[3], [(0, 1440)]);
    expect(w[4], [(660, 780)]); // 11:00 – 1:00 PM starts in the morning
    expect(w[5], isEmpty);
    expect(w[6], [(0, 120)]); // 12:00 – 2:00 AM is midnight to two
  });

  test('open, closing soon, opening soon and closed', () {
    expect(say(at(0, 10)), 'Open until 5 pm');
    expect(say(at(0, 16, 30)), 'Closes soon at 5 pm');
    expect(say(at(0, 8, 15)), 'Opens soon at 9 am');
    expect(say(at(0, 6)), 'Closed until 9 am');
    expect(say(at(0, 18)), 'Closed until noon tomorrow');
    expect(say(at(1, 16)), 'Closed until 7 pm'); // between lunch and dinner
  });

  test('a late night carries into the next morning', () {
    expect(say(at(2, 23)), 'Open until 2 am');
    expect(
      say(at(3, 1)),
      'Closes soon at 2 am',
    ); // Thursday 1 am: still Wednesday's night
    expect(
      say(at(3, 12)),
      'Open until midnight',
    ); // 24 hours, but Friday doesn't start at midnight
  });

  test('closed all day says when it opens next', () {
    expect(say(at(5, 12)), 'Closed until midnight tomorrow');
    // Friday afternoon, after hours; Saturday is closed
    expect(say(at(4, 14)), 'Closed until Sun midnight');
    expect(
      openState([
        'Monday: Closed',
        'Tuesday: 9:00 AM – 5:00 PM',
      ], at(0, 12)).toString(),
      'Closed until 9 am tomorrow',
    );
    expect(openState(['Monday: Closed'], at(0, 12)).toString(), 'Closed today');
  });

  test(
    'somewhere else in the world: only today\'s hours, no open or closed',
    () {
      expect(say(at(0, 10), local: false), '9 am – 5 pm today');
      expect(say(at(1, 10), local: false), 'Noon – 3 pm, 7 pm – 11 pm today');
      expect(say(at(3, 10), local: false), 'Open 24 hours today');
      expect(say(at(5, 10), local: false), 'Closed today');
    },
  );

  test('lines it cannot read are left alone', () {
    expect(openState(['Mo-Su 08:00-22:00'], at(0, 10)), isNull);
    expect(openState(['lunes: 9:00–22:00'], at(0, 10)), isNull);
    expect(weekLines(['Mo-Su 08:00-22:00'], at(0, 10)), isNull);
    expect(
      openState(['Monday: 9:00–22:00'], at(0, 21, 30)).toString(),
      'Closes soon at 10 pm',
    );
    final (rows, today) = weekLines(week, at(1, 10))!;
    expect(rows.first, ('Monday', '9:00 AM – 5:00 PM'));
    expect(today, 1);
  });
}
