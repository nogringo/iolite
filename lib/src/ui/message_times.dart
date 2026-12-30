import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';

import 'l10n.dart';

DateTime dateOf(int createdAt) =>
    DateTime.fromMillisecondsSinceEpoch(createdAt * 1000);

String hourOf(BuildContext context, int createdAt) =>
    TimeOfDay.fromDateTime(dateOf(createdAt)).format(context);

/// In UTC, or a change of hour would make a day 23 hours long.
int _daysAgo(DateTime time) {
  final now = DateTime.now();
  return DateTime.utc(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime.utc(time.year, time.month, time.day)).inDays;
}

// French writes "samedi" in lowercase, even at the start of a line
String _capitalized(String date) => date[0].toUpperCase() + date.substring(1);

String formatTime(BuildContext context, int createdAt) {
  final time = dateOf(createdAt);
  final material = MaterialLocalizations.of(context);
  return switch (_daysAgo(time)) {
    0 => hourOf(context, createdAt),
    1 => context.l10n.yesterday,
    >= 2 && < 7 => _capitalized(
      DateFormat.EEEE(Localizations.localeOf(context).toString()).format(time),
    ),
    _ when time.year == DateTime.now().year => material.formatShortMonthDay(
      time,
    ),
    _ => material.formatShortDate(time),
  };
}

/// The day of [createdAt], above the messages of that day.
String formatDay(BuildContext context, int createdAt) {
  final day = dateOf(createdAt);
  final now = DateTime.now();
  if (DateUtils.isSameDay(day, now)) return context.l10n.today;
  if (DateUtils.isSameDay(day, DateTime(now.year, now.month, now.day - 1))) {
    return context.l10n.yesterday;
  }
  final locale = Localizations.localeOf(context).toString();
  return _capitalized(
    day.year == now.year
        ? DateFormat.MMMMEEEEd(locale).format(day)
        : DateFormat.yMMMMEEEEd(locale).format(day),
  );
}

/// [seconds] in the largest unit that counts them whole.
String formatTimer(AppLocalizations l10n, int seconds) {
  if (seconds % 604800 == 0) return l10n.weeks(seconds ~/ 604800);
  if (seconds % 86400 == 0) return l10n.days(seconds ~/ 86400);
  if (seconds % 3600 == 0) return l10n.hours(seconds ~/ 3600);
  return l10n.minutes((seconds / 60).ceil());
}
