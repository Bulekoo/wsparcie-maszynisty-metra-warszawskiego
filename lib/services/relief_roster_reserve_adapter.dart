import '../models/relief_break.dart';
import '../models/relief_roster.dart';

/// Wynik budowy puli rezerwowych z Płachty: gotowa lista dla silnika plus
/// ostrzeżenia o pominiętych wpisach (np. stacja spoza obsługiwanej linii).
class RosterReserveResult {
  final List<Reserve> reserves;
  final List<String> warnings;

  const RosterReserveResult({required this.reserves, required this.warnings});

  static const empty = RosterReserveResult(reserves: [], warnings: []);
}

/// Buduje pulę rezerwowych ([Reserve]) z żywej Płachty ([ReliefRoster])
/// zamiast ręcznego wpisywania jak w dawnym `relief_reserve_store.dart` —
/// Płachta zostaje jedynym źródłem prawdy "kto dziś dyżuruje gdzie". Czysto
/// jednokierunkowy odczyt: nie dotyka `ReliefEntry`/Firestore, więc Płachta
/// zostaje ogólnym narzędziem dla swoich innych konsumentów (STP, banery
/// zmiany) — nie jest sprzężona z niczym specyficznym dla planowania przerw.
///
/// Ręczne nadpisania per rezerwowy (blocked/maxJobs/pins/manualOnly/
/// availFrom/availTo) NIE są tu ustawiane — [Reserve] wraca z domyślnymi
/// (pustymi) wartościami tych pól; ekran nakłada je w pamięci sesji, patrz
/// `ReliefBreakPlannerScreen`.
RosterReserveResult reservesFromRoster(ReliefRoster roster, {required int shift}) {
  final reserves = <Reserve>[];
  final warnings = <String>[];
  for (final station in roster.stations) {
    final code = BreakStationCode.fromCode(station.name.trim());
    if (code == null) {
      if (station.entries.any((e) => e.shift == shift)) {
        warnings.add('Płachta ma stację "${station.name}" spoza obsługiwanej linii — pominięto.');
      }
      continue;
    }
    for (final entry in station.entries) {
      if (entry.shift != shift) continue;
      // Skreślony wpis (UW, HDK, NG…) zostaje na Płachcie WYŁĄCZNIE jako
      // zapis historyczny obok nowego wpisu z zastępstwem ("Skreśl i
      // zastąp" w DutyRosterScreen) — ta osoba dziś nie dyżuruje, więc
      // planowanie jej przerw dawałoby plan z nieobecnym rezerwowym.
      if (entry.strike != null) continue;
      final name = entry.name.trim();
      if (name.isEmpty) continue;
      final evidence = entry.evidenceNumber.trim();
      final id = evidence.isNotEmpty ? 'ev:$evidence' : 'nm:${station.name}:$name';
      reserves.add(Reserve(id: id, name: name, station: code));
    }
  }
  return RosterReserveResult(reserves: reserves, warnings: warnings);
}
