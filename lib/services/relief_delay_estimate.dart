import '../data/repositories/shift_repository.dart';

/// Szacuje "z grubsza" bieżące opóźnienie linii na podstawie już
/// potwierdzonych odjazdów aktywnych służb (Zegar punktualności) — mediana
/// (odporniejsza na wartości odstające niż średnia dla garstki próbek)
/// ostatniego potwierdzonego `deltaSeconds` każdej aktywnej służby na danej
/// linii. Zwraca `null`, gdy żadna aktywna służba na tej linii nie ma
/// jeszcze potwierdzonego odjazdu.
///
/// To tylko PODPOWIEDŹ do ręcznie edytowalnego pola opóźnienia w generatorze
/// przerw — "z grubsza" wystarczy, nie jest to live-polling ani precyzyjny
/// pomiar per obieg.
Future<int?> estimateLineDelayMinutes(ShiftRepository repo, {required String lineName}) async {
  final shifts = await repo.getAllActiveShifts();
  final deltas = <int>[];
  for (final s in shifts) {
    if (s.lineName != lineName) continue;
    if (s.departures.isEmpty) continue;
    deltas.add(s.departures.last.deltaSeconds);
  }
  if (deltas.isEmpty) return null;
  deltas.sort();
  final mid = deltas.length ~/ 2;
  final medianSeconds = deltas.length.isOdd ? deltas[mid] : ((deltas[mid - 1] + deltas[mid]) / 2).round();
  return (medianSeconds / 60).round();
}
