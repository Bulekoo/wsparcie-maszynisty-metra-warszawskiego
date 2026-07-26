import '../models/team_shift_hours.dart';

/// Okno widoczności banera zmiany / wyprzedzenia przypomnień — od
/// [windowStart] ([leadTime] przed rozpoczęciem zmiany) do [windowEnd]
/// ([endGrace] po jej zakończeniu). Wspólna, czysta matematyka dat, używana
/// zarówno przez baner na ekranie głównym jak i ShiftReminderScheduler, żeby
/// przeliczanie granicy doby (zmiana zaczynająca/kończąca się po północy)
/// istniało w jednym miejscu.
class ShiftVisibilityWindow {
  final DateTime shiftStart;
  final DateTime shiftEnd;
  final DateTime windowStart;
  final DateTime windowEnd;

  const ShiftVisibilityWindow({
    required this.shiftStart,
    required this.shiftEnd,
    required this.windowStart,
    required this.windowEnd,
  });

  bool contains(DateTime now) =>
      !now.isBefore(windowStart) && !now.isAfter(windowEnd);
}

/// Liczy okno widoczności dla zmiany rozpoczynającej się w dniu
/// [rosterDateKey] (format "yyyy-MM-dd", tak jak CrewRoster.date) wg godzin
/// [hours]. Zmiana kończąca się następnego dnia ([ShiftWindow.wrapsToNextDay])
/// ma [shiftEnd] poprawnie przesunięty o dzień.
ShiftVisibilityWindow shiftVisibilityWindow({
  required String rosterDateKey,
  required ShiftWindow hours,
  Duration leadTime = const Duration(hours: 8),
  Duration endGrace = const Duration(minutes: 15),
}) {
  final parts = rosterDateKey.split('-');
  final rosterDate = DateTime(
    int.parse(parts[0]),
    int.parse(parts[1]),
    int.parse(parts[2]),
  );
  final shiftStart = rosterDate.add(Duration(minutes: hours.startMinutes));
  var shiftEnd = rosterDate.add(Duration(minutes: hours.endMinutes));
  if (hours.wrapsToNextDay) {
    shiftEnd = shiftEnd.add(const Duration(days: 1));
  }
  return ShiftVisibilityWindow(
    shiftStart: shiftStart,
    shiftEnd: shiftEnd,
    windowStart: shiftStart.subtract(leadTime),
    windowEnd: shiftEnd.add(endGrace),
  );
}
