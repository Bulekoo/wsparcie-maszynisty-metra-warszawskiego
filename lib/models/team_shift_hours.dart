/// Okno jednej zmiany w minutach od północy. [endMinutes] mniejsze lub
/// równe [startMinutes] oznacza, że zmiana kończy się następnego dnia (np.
/// zmiana III: 22:00-6:00).
class ShiftWindow {
  final int startMinutes;
  final int endMinutes;

  const ShiftWindow({required this.startMinutes, required this.endMinutes});

  bool get wrapsToNextDay => endMinutes <= startMinutes;

  String get label =>
      '${_fmt(startMinutes)}-${_fmt(endMinutes)}${wrapsToNextDay ? ' (+1)' : ''}';

  static String _fmt(int minutes) {
    final h = (minutes ~/ 60) % 24;
    final m = minutes % 60;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
  }

  Map<String, dynamic> toMap() => {'start': startMinutes, 'end': endMinutes};

  static ShiftWindow? fromMap(Map<String, dynamic>? map) {
    if (map == null) return null;
    final start = map['start'] as int?;
    final end = map['end'] as int?;
    if (start == null || end == null) return null;
    return ShiftWindow(startMinutes: start, endMinutes: end);
  }
}

/// Godziny do 3 zmian jednej drużyny — null oznacza że ta zmiana nie
/// występuje dla tej drużyny (np. drużyna 25 nie ma zmiany III).
class TeamShiftHours {
  final ShiftWindow? shift1;
  final ShiftWindow? shift2;
  final ShiftWindow? shift3;

  const TeamShiftHours({this.shift1, this.shift2, this.shift3});

  ShiftWindow? forShift(int n) => switch (n) {
    1 => shift1,
    2 => shift2,
    _ => shift3,
  };

  bool get isEmpty => shift1 == null && shift2 == null && shift3 == null;

  Map<String, dynamic> toMap() => {
    if (shift1 != null) 'shift1': shift1!.toMap(),
    if (shift2 != null) 'shift2': shift2!.toMap(),
    if (shift3 != null) 'shift3': shift3!.toMap(),
  };

  factory TeamShiftHours.fromMap(Map<String, dynamic> map) => TeamShiftHours(
    shift1: ShiftWindow.fromMap(map['shift1'] as Map<String, dynamic>?),
    shift2: ShiftWindow.fromMap(map['shift2'] as Map<String, dynamic>?),
    shift3: ShiftWindow.fromMap(map['shift3'] as Map<String, dynamic>?),
  );
}

/// Skonfigurowane godziny pracy drużyn 1-36 — wspólne dla obu linii (ten sam
/// numer drużyny ma te same godziny niezależnie od M1/M2). Steruje
/// widocznością banera zmiany (patrz shift_visibility.dart) i przypomnieniami
/// przed rozpoczęciem służby (patrz ShiftReminderScheduler). Brak wpisu dla
/// danego numeru drużyny oznacza, że obie te funkcje są dla niej wyłączone —
/// baner działa wtedy po staremu, bez okna czasowego.
class TeamShiftHoursSettings {
  final Map<int, TeamShiftHours> byTeam;

  const TeamShiftHoursSettings({this.byTeam = const {}});

  TeamShiftHours? forTeamNumber(int? teamNumber) =>
      teamNumber == null ? null : byTeam[teamNumber];

  /// Domyślny, prawdziwy rozkład godzin drużyn — podany przez instruktora
  /// prowadzącego płachtę. Drużyny 32-36 celowo pominięte (nieznane w chwili
  /// wdrożenia) — admin może je uzupełnić w panelu.
  static TeamShiftHoursSettings defaults() {
    const pattern6 = TeamShiftHours(
      shift1: ShiftWindow(startMinutes: 6 * 60, endMinutes: 14 * 60),
      shift2: ShiftWindow(startMinutes: 14 * 60, endMinutes: 22 * 60),
      shift3: ShiftWindow(startMinutes: 22 * 60, endMinutes: 6 * 60),
    );
    const pattern5 = TeamShiftHours(
      shift1: ShiftWindow(startMinutes: 5 * 60, endMinutes: 13 * 60),
      shift2: ShiftWindow(startMinutes: 13 * 60, endMinutes: 21 * 60),
      shift3: ShiftWindow(startMinutes: 21 * 60, endMinutes: 5 * 60),
    );
    const team25 = TeamShiftHours(
      shift1: ShiftWindow(startMinutes: 5 * 60, endMinutes: 13 * 60),
      shift2: ShiftWindow(startMinutes: 14 * 60, endMinutes: 22 * 60),
    );
    const team28and31 = TeamShiftHours(
      shift1: ShiftWindow(startMinutes: 5 * 60, endMinutes: 13 * 60),
      shift2: ShiftWindow(startMinutes: 13 * 60 + 30, endMinutes: 21 * 60 + 30),
    );

    final byTeam = <int, TeamShiftHours>{};
    for (final n in [...List.generate(16, (i) => i + 1), 21, 24]) {
      byTeam[n] = pattern6;
    }
    for (final n in [
      17, 18, 19, 20, //
      22, 23, //
      26, 27, //
      29, 30, //
    ]) {
      byTeam[n] = pattern5;
    }
    byTeam[25] = team25;
    byTeam[28] = team28and31;
    byTeam[31] = team28and31;
    return TeamShiftHoursSettings(byTeam: byTeam);
  }

  Map<String, dynamic> toMap() => {
    'byTeam': byTeam.map((n, hours) => MapEntry(n.toString(), hours.toMap())),
  };

  /// Zaczyna od [defaults] i nadpisuje wpisami z Firestore — dokument, który
  /// zmienia tylko jedną drużynę, i tak zwraca poprawne domyślne godziny dla
  /// reszty. Brak dokumentu w ogóle (dane == null) zwraca same domyślne.
  ///
  /// Wpis drużyny bez żadnej zmiany (pusta mapa, tak zapisuje panel
  /// administratora po wyczyszczeniu wszystkich pól) to JAWNE wyłączenie —
  /// drużyna znika z wyniku, a nie wraca do domyślnych. Bez tego
  /// rozróżnienia wyłączenie okna banera/przypomnień dla drużyny z domyślnymi
  /// godzinami było niemożliwe: brak klucza = domyślne.
  factory TeamShiftHoursSettings.fromMap(Map<String, dynamic>? data) {
    final result = Map<int, TeamShiftHours>.from(defaults().byTeam);
    final rawByTeam = data?['byTeam'] as Map?;
    if (rawByTeam != null) {
      for (final entry in rawByTeam.entries) {
        final n = int.tryParse(entry.key as String);
        if (n == null) continue;
        final hours = TeamShiftHours.fromMap(
          Map<String, dynamic>.from(entry.value as Map),
        );
        if (hours.isEmpty) {
          result.remove(n);
        } else {
          result[n] = hours;
        }
      }
    }
    return TeamShiftHoursSettings(byTeam: result);
  }
}
