import '../models/crew_roster.dart';
import '../models/train_number_change.dart';

/// Czysta logika scalania edycji płachty z AKTUALNYM dokumentem z Firestore.
/// Płachta to jeden dokument nadpisywany w całości (set() bez merge), więc
/// każdy ekran, który zapisuje, musi zbudować nowy stan na bazie tego, co
/// jest teraz na serwerze — a nie na bazie migawki z chwili otwarcia ekranu
/// ani od zera. Inaczej zapis cicho kasuje cudze przydziały, zatwierdzenie
/// i historię zmian numerów pociągów (patrz komentarz nad
/// [CrewRoster.copyWith]). Wyciągnięte tu, żeby dało się to testować bez
/// Firestore.

CrewRoster _baseFor(CrewRoster? current, String line, String date) =>
    current ?? CrewRoster(line: line, date: date, teams: const []);

/// Nakłada drużyny odczytane ze zdjęcia na aktualną płachtę. W istniejącej
/// drużynie podmienia tylko obsadę zmian (obieg/pociąg zostaje, bo zdjęcie
/// go nie niesie wiarygodnie), nowe drużyny dopisuje. Wszystko poza listą
/// drużyn (zatwierdzenie, historia zmian) przechodzi z [current] bez zmian.
///
/// Zmiana ze skreśleniem ([ShiftAssignment.machinistStrike]) zostaje taka,
/// jak jest na serwerze: skreślenie to ręczna korekta zrobiona w dniu służby
/// (urlop na żądanie, HDK...) razem z wpisanym zastępstwem, a zdjęcie
/// papierowej płachty niesie co najwyżej przekreślone nazwisko, którego
/// model czytać nie umie — import nadpisywałby więc zastępstwo pierwotnym,
/// nieobecnym maszynistą i bez śladu kasował samo skreślenie.
CrewRoster applyImportedCrewTeams({
  required CrewRoster? current,
  required String line,
  required String date,
  required Iterable<CrewTeam> imported,
}) {
  final base = _baseFor(current, line, date);
  final teams = List<CrewTeam>.from(base.teams);
  for (final team in imported) {
    final index = teams.indexWhere((t) => t.id == team.id);
    if (index != -1) {
      final existing = teams[index];
      teams[index] = existing.copyWith(
        shift1: _importedShiftOrStruck(existing.shift1, team.shift1),
        shift2: _importedShiftOrStruck(existing.shift2, team.shift2),
        shift3: _importedShiftOrStruck(existing.shift3, team.shift3),
      );
    } else {
      teams.add(team);
    }
  }
  return base.copyWith(teams: teams);
}

ShiftAssignment _importedShiftOrStruck(
  ShiftAssignment existing,
  ShiftAssignment imported,
) => existing.machinistStrike != null ? existing : imported;

/// Nakłada edycję JEDNEJ drużyny (obieg/pociąg albo jedna zmiana) na aktualną
/// płachtę. [edit] dostaje drużynę w stanie z [current] — nie z migawki
/// sprzed otwarcia dialogu — więc równoległe zmiany innych pól tej samej
/// drużyny (np. ktoś wpisał zmianę II, gdy my edytowaliśmy zmianę I) i innych
/// drużyn zostają. Drużyny, której jeszcze nie ma, [edit] dostaje pustą.
/// [logEntry] (powód zmiany pociągu na zatwierdzonej płachcie) dopisuje się
/// do historii z [current].
CrewRoster applyTeamEdit({
  required CrewRoster? current,
  required String line,
  required String date,
  required String teamId,
  required CrewTeam Function(CrewTeam current) edit,
  TrainNumberChangeLogEntry? logEntry,
}) {
  final base = _baseFor(current, line, date);
  final teams = List<CrewTeam>.from(base.teams);
  final index = teams.indexWhere((t) => t.id == teamId);
  if (index != -1) {
    teams[index] = edit(teams[index]);
  } else {
    teams.add(edit(CrewTeam(id: teamId)));
  }
  return base.copyWith(
    teams: teams,
    trainNumberChanges: logEntry == null
        ? null
        : [...base.trainNumberChanges, logEntry],
  );
}

/// Nakłada obiegi/pociągi wpisane w tabelce szybkiej edycji na aktualną
/// płachtę. Tabelka edytuje WYŁĄCZNIE pole obieg+pociąg, więc tylko ono
/// jest przepisywane — obsada zmian, skreślenia itd. zostają takie, jakie
/// są teraz na serwerze (ktoś mógł je zmienić, gdy tabelka była otwarta).
/// Drużyna, której nie ma już w aktualnym dokumencie, nie jest wskrzeszana
/// z migawki — chyba że dokumentu w ogóle jeszcze nie było albo instruktor
/// coś jej faktycznie wpisał. Nowe wpisy historii dopisują się do aktualnej
/// listy, nie do tej z chwili otwarcia ekranu.
CrewRoster applyObiegEdits({
  required CrewRoster? current,
  required String line,
  required String date,
  required Iterable<CrewTeam> edited,
  Iterable<TrainNumberChangeLogEntry> newLogEntries = const [],
}) {
  final base = _baseFor(current, line, date);
  final teams = List<CrewTeam>.from(base.teams);
  for (final team in edited) {
    final index = teams.indexWhere((t) => t.id == team.id);
    if (index != -1) {
      teams[index] = teams[index].copyWith(obiegAndTrain: team.obiegAndTrain);
    } else if (current == null || team.obiegAndTrain.isNotEmpty) {
      teams.add(team);
    }
  }
  final log = newLogEntries.toList();
  return base.copyWith(
    teams: teams,
    trainNumberChanges: log.isEmpty
        ? null
        : [...base.trainNumberChanges, ...log],
  );
}
