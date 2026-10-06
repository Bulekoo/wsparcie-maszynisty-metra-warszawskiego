import '../models/crew_roster.dart' show isInstructorTeamId, teamIdForArabicNumber;
import '../models/monthly_schedule.dart' show reserveSectionId;

/// Rozpoznawanie etykiety sekcji grafiku miesięcznego (patrz
/// GrafikPhotoImportScreen) — wyciągnięte z ekranu, żeby dało się
/// przetestować same reguły dopasowania bez widgetów.

/// Numer drużyny musi stać bezpośrednio po słowie "Drużyna" (po
/// separatorach albo "nr"), nie gdziekolwiek dalej w etykiecie: "Drużyna
/// M1" — tak aplikacja sama podpisuje drużynę instruktorów na płachcie, więc
/// tak też bywa w ręcznie przygotowanym JSON-ie — to drużyna instruktorów,
/// a nie drużyna I z "1" wyłuskaną spod "M".
final _teamNumberInLabel = RegExp(
  r'dru[żz]yn[ae][\s:\-–.]*(?:nr\.?\s*)?(\d+)',
  caseSensitive: false,
);

// Ten sam rdzeń wzorca co isInstructorTeamId (crew_roster.dart), tylko jako
// wyszukiwanie tokenu GDZIEKOLWIEK w etykiecie (z granicami słowa) zamiast
// dopasowania całego ciągu — bo etykieta sekcji ma dookoła inny tekst (np.
// "Linia 1 - M1", "Linia 1 - MI"), którego separator bywa różny (myślnik,
// dwukropek, sama spacja).
final _instructorTokenSearch = RegExp(r'\bM\s*(?:\d+|I{1,2})\b', caseSensitive: false);

/// Czy etykieta sekcji zawiera gdzieś token wyglądający jak drużyna
/// instruktorów (np. "M1", "MI", "M I") — najpierw znajduje kandydata
/// (patrz [_instructorTokenSearch]), potem potwierdza go przez
/// [isInstructorTeamId] (ta sama reguła co przy imporcie płachty dnia), żeby
/// nie trzymać dwóch rozjeżdżających się definicji "wygląda jak M1".
bool hasInstructorToken(String rawLabel) {
  final match = _instructorTokenSearch.firstMatch(rawLabel);
  return match != null && isInstructorTeamId(match.group(0)!);
}

/// Numer drużyny z etykiety (np. "Linia 1 - Drużyna 19" -> 19), null gdy
/// etykieta nie podpisuje konkretnej drużyny numerem.
int? teamNumberInLabel(String rawLabel) {
  final match = _teamNumberInLabel.firstMatch(rawLabel);
  return match == null ? null : int.tryParse(match.group(1)!);
}

/// Rozwiązuje surową etykietę sekcji do id/etykiety używanych w naszym
/// systemie: drużyna numerowana (cyfrą arabską na grafiku, rzymską u nas —
/// patrz [teamIdForArabicNumber]), drużyna instruktorów danej linii albo
/// jedna z niezależnych grup rezerwy.
({String id, String label, bool isReserve}) resolveGrafikSectionLabel({
  required String line,
  required String rawLabel,
}) {
  final n = teamNumberInLabel(rawLabel);
  if (n != null) {
    final id = teamIdForArabicNumber(line, n);
    if (id != null) return (id: id, label: 'Drużyna $id', isReserve: false);
  }
  // Sekcja drużyny instruktorów bywa podpisana samą nazwą linii (np.
  // "Linia 1 - M1"), bez słowa "Drużyna" — rozpoznajemy ją osobno,
  // zamiast wpadała do rezerwy razem z prawdziwymi rezerwowymi.
  if (hasInstructorToken(rawLabel)) {
    return (id: line, label: 'Drużyna $line', isReserve: false);
  }
  // Rezerwa dzieli się na kilka niezależnych grup wg przypisania (np.
  // "Rezerwa A01", "Rezerwa A11/A23", "1/PM5") — każda taka etykieta to
  // WŁASNA sekcja, nie jedna wspólna pula (patrz reserveSectionId).
  final cleaned = rawLabel.trim().isEmpty ? 'Rezerwa' : rawLabel.trim();
  return (id: reserveSectionId(cleaned), label: cleaned, isReserve: true);
}
