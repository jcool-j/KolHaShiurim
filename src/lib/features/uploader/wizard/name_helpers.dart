import 'package:kosher_dart/kosher_dart.dart';
import 'package:kol_hashiurim/utils/lesson_file_name.dart';

/// Text pieces the recorder can add to the file name with one button each.
/// Every piece follows the date chosen in the calendar.

/// Hebrew date, e.g. "טז סיון".
String hebrewDatePiece(JewishDate date) =>
    '${hebrewDayText(date)} ${hebrewMonthText(date)}';

/// Gregorian date, e.g. "16.06.2027".
String gregorianDatePiece(JewishDate date) {
  final d = date.getGregorianCalendar();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}.${d.year}';
}

/// Weekday and weekly parsha, e.g. "רביעי ויצא".
String weekdayAndParshaPiece(JewishDate date) {
  final weekday = hebrewWeekdayName(date);
  final daysToShabbat = 7 - date.getDayOfWeek();
  // Calendar-day arithmetic: DateTime.add(Duration) uses 24-hour blocks and
  // lands on the previous day at 23:00 across the autumn DST change.
  final g = date.getGregorianCalendar();
  final shabbat = DateTime(g.year, g.month, g.day + daysToShabbat);
  final calendar = JewishCalendar.fromDateTime(shabbat)..inIsrael = true;
  final formatter = HebrewDateFormatter()..hebrewFormat = true;
  final parsha = formatter.formatParsha(calendar);
  return parsha.isEmpty ? weekday : '$weekday $parsha';
}

/// Hebrew year without the thousands, e.g. "תשפז".
String hebrewYearPiece(JewishDate date) {
  final formatter = HebrewDateFormatter()
    ..hebrewFormat = true
    ..useGershGershayim = false;
  return formatter.formatHebrewNumber(date.getJewishYear() % 1000);
}

/// Returns [name] when it is free in [existing]. When it is taken, picks a
/// free variant automatically instead of overwriting: a name that starts with
/// a lesson number gets the folder's next free number, and any other name
/// gets a " (2)", " (3)"... suffix. Comparison ignores case (Windows).
String availableFileName(Iterable<String> existing, String name) {
  final lower = existing.map((e) => e.toLowerCase()).toSet();
  bool taken(String candidate) => lower.contains(candidate.toLowerCase());
  if (!taken(name)) return name;
  final numbered = RegExp(r'^(\d+)(\s*-.*)$').firstMatch(name);
  if (numbered != null) {
    final candidate = '${nextLessonNumber(existing)}${numbered.group(2)}';
    if (!taken(candidate)) return candidate;
  }
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  for (var i = 2;; i++) {
    final candidate = '$stem ($i)$ext';
    if (!taken(candidate)) return candidate;
  }
}

/// Next lesson number for a folder, from names that start with "NN-".
int nextLessonNumber(Iterable<String> fileNames) {
  final regex = RegExp(r'^(\d+)\s*-');
  var max = 0;
  for (final name in fileNames) {
    final match = regex.firstMatch(name);
    final value = match == null ? null : int.tryParse(match.group(1)!);
    if (value != null && value > max) {
      max = value;
    }
  }
  return max + 1;
}

/// Inserts [piece] into [text] at [start]..[end] (the selection), adding a
/// space on each side when needed. Returns the new text and the cursor offset.
({String text, int cursor}) insertPiece(
  String text,
  int start,
  int end,
  String piece,
) {
  final s = start < 0 || start > text.length ? text.length : start;
  final e = end < s || end > text.length ? s : end;
  final before = text.substring(0, s);
  final after = text.substring(e);
  final prefix = before.isEmpty || before.endsWith(' ') ? '' : ' ';
  final suffix = after.isEmpty || after.startsWith(' ') ? '' : ' ';
  final inserted = '$prefix$piece$suffix';
  return (text: '$before$inserted$after', cursor: before.length + inserted.length);
}
