import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/crew_roster.dart';
import '../models/team_shift_hours.dart';
import '../utils/shift_visibility.dart';
import 'app_notification_service.dart';
import 'auth_service.dart';
import 'crew_roster_sync_service.dart';
import 'team_shift_hours_service.dart';

/// Przypomnienia przed rozpoczęciem służby — 10h, 8h i 1h przed. Godzina
/// startu liczona jest tak samo jak okno widoczności banera zmiany (patrz
/// shift_visibility.dart) — drużyna bez skonfigurowanych godzin (patrz
/// TeamShiftHoursService) nie generuje żadnych przypomnień, bo nie ma skąd
/// wziąć godziny startu.
///
/// Na urządzeniach natywnych korzysta z prawdziwego zaplanowanego
/// powiadomienia (patrz AppNotificationService.scheduleAt) pod trzema
/// stałymi identyfikatorami — każde wywołanie [refresh] najpierw kasuje te
/// trzy id, potem planuje od nowa tylko te, których termin jeszcze nie
/// minął. Dzięki temu wywoływanie tego przy każdym wejściu na ekran główny
/// (tak jak reszta sprawdzeń związanych ze służbą — patrz
/// HomeScreen._loadHandover) jest bezpieczne i nie dubluje powiadomień.
///
/// Na webie prawdziwe planowanie nie istnieje (Web Notification API), więc
/// zamiast tego robimy doraźne sprawdzenie przy każdym wejściu na ekran —
/// jeśli właśnie mijamy jeden z progów wyprzedzenia, pokazujemy
/// powiadomienie od razu, z jednorazowym zabezpieczeniem przez
/// SharedPreferences (żeby nie pokazywało się ponownie przy każdym reloadzie
/// w tym samym oknie).
class ShiftReminderScheduler {
  static const _lines = ['M1', 'M2'];
  static const _leadTimes = {
    9101: Duration(hours: 10),
    9102: Duration(hours: 8),
    9103: Duration(hours: 1),
  };
  static const _webTolerance = Duration(minutes: 3);

  Future<void> refresh(AppUser appUser) async {
    if (appUser.serviceNumber.isEmpty) return;
    try {
      final hoursSettings = await TeamShiftHoursService().get();
      final shiftStart = await _findNextShiftStart(appUser, hoursSettings);

      if (kIsWeb) {
        if (shiftStart != null) {
          await _webOpportunisticCheck(shiftStart);
        }
        return;
      }

      for (final id in _leadTimes.keys) {
        await AppNotificationService().cancelScheduled(id);
      }
      if (shiftStart == null) return;
      final now = DateTime.now();
      for (final entry in _leadTimes.entries) {
        final target = shiftStart.subtract(entry.value);
        if (target.isAfter(now)) {
          await AppNotificationService().scheduleAt(
            id: entry.key,
            title: 'Zbliża się służba',
            body:
                'Zaczynasz służbę o ${DateFormat('HH:mm').format(shiftStart)} '
                '(za ${entry.value.inHours}h)',
            at: target,
          );
        }
      }
    } catch (_) {
      // Brak sieci/dostępu — po prostu nie zaplanujemy/pokażemy przypomnienia.
    }
  }

  Future<void> _webOpportunisticCheck(DateTime shiftStart) async {
    final now = DateTime.now();
    final prefs = await SharedPreferences.getInstance();
    final shiftKey = shiftStart.toIso8601String();
    for (final entry in _leadTimes.entries) {
      final target = shiftStart.subtract(entry.value);
      final diff = now.difference(target);
      if (diff < Duration.zero || diff > _webTolerance) continue;
      final prefKey = 'shift_reminder_shown_${shiftKey}_${entry.value.inHours}h';
      if (prefs.getBool(prefKey) == true) continue;
      await AppNotificationService().show(
        title: 'Zbliża się służba',
        body:
            'Zaczynasz służbę o ${DateFormat('HH:mm').format(shiftStart)} '
            '(za ${entry.value.inHours}h)',
      );
      await prefs.setBool(prefKey, true);
    }
  }

  /// Szuka najbliższego przyszłego startu zmiany dla tej osoby w dzisiejszej
  /// i jutrzejszej płachcie (10h wyprzedzenia może sięgać w jutrzejszą
  /// zmianę I) — tylko dla drużyn ze skonfigurowanymi godzinami.
  Future<DateTime?> _findNextShiftStart(
    AppUser appUser,
    TeamShiftHoursSettings hoursSettings,
  ) async {
    final crewSync = CrewRosterSyncService();
    final now = DateTime.now();
    final dateFormat = DateFormat('yyyy-MM-dd');
    final todayKey = dateFormat.format(now);
    final tomorrowKey = dateFormat.format(now.add(const Duration(days: 1)));

    DateTime? earliest;
    for (final dateKey in [todayKey, tomorrowKey]) {
      for (final line in _lines) {
        final roster = await crewSync.get(line: line, date: dateKey);
        if (roster == null) continue;
        final match = _matchRosterShift(roster, appUser.serviceNumber);
        if (match == null) continue;
        final hours = hoursSettings
            .forTeamNumber(arabicNumberForTeamId(match.team.id))
            ?.forShift(match.myShift);
        if (hours == null) continue;
        final start = shiftVisibilityWindow(
          rosterDateKey: dateKey,
          hours: hours,
        ).shiftStart;
        if (start.isAfter(now) &&
            (earliest == null || start.isBefore(earliest))) {
          earliest = start;
        }
      }
    }
    return earliest;
  }

  ({CrewTeam team, int myShift})? _matchRosterShift(
    CrewRoster roster,
    String serviceNumber,
  ) {
    for (final team in roster.teams) {
      final shifts = {1: team.shift1, 2: team.shift2, 3: team.shift3};
      for (final entry in shifts.entries) {
        if (entry.value.machinistEvidenceNumber == serviceNumber ||
            entry.value.traineeEvidenceNumber == serviceNumber) {
          return (team: team, myShift: entry.key);
        }
      }
    }
    return null;
  }
}
