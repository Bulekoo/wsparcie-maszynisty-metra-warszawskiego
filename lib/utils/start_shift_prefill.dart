import 'roster_codes.dart';

/// Czysta logika automatycznego uzupełniania ekranu "Rozpocznij służbę" z
/// dzisiejszej płachty (patrz StartShiftScreen._prefillFromRoster) —
/// wyciągnięta, żeby dało się ją przetestować bez Firestore i widgetów.

/// Wynik dopasowania kodu obieg+pociąg z płachty (np. "01082") do obiegów
/// dostępnych w rozkładzie dla wybranej linii i typu dnia.
class RosterPrefill {
  /// Obieg dokładnie tak, jak nazywa go rozkład (np. "1", "D14") — null,
  /// gdy w rozkładzie nie ma obiegu o tym numerze.
  final String? obiegNumber;
  final String trainNumber;

  const RosterPrefill({required this.obiegNumber, required this.trainNumber});

  /// Czy wszystko, co obiecuje baner "uzupełnione z płachty", faktycznie
  /// zostało uzupełnione.
  bool get isComplete => obiegNumber != null && trainNumber.isNotEmpty;
}

final _digits = RegExp(r'\d+');

/// null, gdy kod nie ma formatu 5 cyfr (nie ma czego dopasowywać).
///
/// Płachta zapisuje obieg dwiema cyframi, bez litery — "14082" na M1 to
/// obieg D14, bo na jednej linii i typie dnia numery obiegów bez litery,
/// z "D" i z "S" nie powtarzają się (1-13, D14-D22, S23-S36). Dlatego po
/// nieudanym dokładnym dopasowaniu porównujemy samą część liczbową — ale
/// tylko gdy pasuje DOKŁADNIE JEDEN obieg (np. "01" pasowałoby do "1" i
/// "RR01"): przy niejednoznaczności lepiej nic nie podstawiać, niż
/// podstawić zły obieg.
RosterPrefill? resolveRosterPrefill({
  required String code,
  required Iterable<String> obiegNumbers,
}) {
  if (!RegExp(r'^\d{5}$').hasMatch(code)) return null;
  final obiegRaw = obiegPart(code);
  final obiegValue = int.parse(obiegRaw);
  final trainNumber = trainPart(code);

  for (final o in obiegNumbers) {
    if (o == obiegRaw || o == obiegValue.toString()) {
      return RosterPrefill(obiegNumber: o, trainNumber: trainNumber);
    }
  }
  final byDigits = obiegNumbers.where((o) {
    final digits = _digits.firstMatch(o)?.group(0);
    return digits != null && int.parse(digits) == obiegValue;
  }).toList();
  return RosterPrefill(
    obiegNumber: byDigits.length == 1 ? byDigits.single : null,
    trainNumber: trainNumber,
  );
}

/// Czy formularz jest nietknięty — tylko wtedy wolno nadpisać go danymi z
/// płachty. Pobranie płachty potrafi trwać kilka sekund (słaby zasięg w
/// tunelu), a formularz jest przez ten czas aktywny: maszynista jadący dziś
/// w zastępstwie innym obiegiem zdąży wybrać linię i obieg, i te wybory
/// nie mogą po cichu przeskoczyć na to, co stoi na płachcie.
bool isStartShiftFormUntouched({
  required int? lineId,
  required String? obiegNumber,
  required String trainNumberText,
}) => lineId == null && obiegNumber == null && trainNumberText.trim().isEmpty;
