import '../models/relief_roster.dart';

/// Czysta logika scalania importu płachty stacji (PM) ze zdjęcia z AKTUALNYM
/// dokumentem — odpowiednik crew_roster_merge.dart dla drugiej płachty.
/// Zdjęcie papierowej płachty niesie tylko czytelne nazwiska: nie niesie
/// skreśleń (przekreślone nazwisko model czyta jak zwykłe albo wcale) ani
/// zwykle uwag o godzinach przerw. Te rzeczy wpisał ręcznie instruktor w
/// dniu służby, więc import nie może ich po cichu kasować.

bool _samePerson(ReliefEntry a, ReliefEntry b) {
  if (a.evidenceNumber.isNotEmpty && b.evidenceNumber.isNotEmpty) {
    return a.evidenceNumber == b.evidenceNumber;
  }
  return a.name.trim().toLowerCase() == b.name.trim().toLowerCase();
}

/// Nakłada stacje odczytane ze zdjęcia na aktualną listę stacji. Dla
/// istniejącej stacji:
/// - wpisy skreślone zostają (to zapis historyczny: kto był, zanim go
///   zastąpiono), a odczytana ze zdjęcia osoba, która na tej zmianie jest
///   już skreślona, NIE wraca — na papierze jest przekreślona, tylko model
///   tego nie widzi;
/// - osoba już wpisana na tej samej zmianie zachowuje swoje uwagi, jeśli
///   odczyt żadnych nie przyniósł;
/// - reszta obsady to to, co odczytano.
/// Nowe stacje dopisują się w całości.
List<ReliefStation> applyImportedReliefStations({
  required List<ReliefStation> current,
  required Iterable<ReliefStation> imported,
}) {
  final stations = List<ReliefStation>.from(current);
  for (final station in imported) {
    final index = stations.indexWhere((s) => s.name == station.name);
    if (index == -1) {
      stations.add(station);
      continue;
    }
    final existing = stations[index].entries;
    final struck = existing.where((e) => e.strike != null).toList();
    final active = existing.where((e) => e.strike == null).toList();
    final merged = <ReliefEntry>[...struck];
    for (final entry in station.entries) {
      final isStruckHere = struck.any(
        (s) => s.shift == entry.shift && _samePerson(s, entry),
      );
      if (isStruckHere) continue;
      final previous = active.cast<ReliefEntry?>().firstWhere(
        (a) => a!.shift == entry.shift && _samePerson(a, entry),
        orElse: () => null,
      );
      if (previous != null && entry.note.isEmpty && previous.note.isNotEmpty) {
        merged.add(
          ReliefEntry(
            name: entry.name,
            evidenceNumber: entry.evidenceNumber,
            note: previous.note,
            shift: entry.shift,
          ),
        );
      } else {
        merged.add(entry);
      }
    }
    stations[index] = ReliefStation(name: station.name, entries: merged);
  }
  return stations;
}
