import '../models/stop_time.dart';

/// Kolejny przystanek z rozkładową godziną PO danym numerze sekwencji w tym
/// samym kursie — pomija przystanki bez godziny (np. techniczne wjazdy).
/// Współdzielone w PunctualityClockScreen: wybór kolejnego przystanku po
/// potwierdzeniu odjazdu i wznowienie po ponownym wejściu na zegar.
StopTime? nextRealStop(List<StopTime> stops, int afterSequence) {
  final currentIndex = stops.indexWhere((s) => s.sequence == afterSequence);
  if (currentIndex == -1) return null;
  for (var i = currentIndex + 1; i < stops.length; i++) {
    if (stops[i].scheduledSeconds != null) return stops[i];
  }
  return null;
}

/// Lustrzane odbicie [nextRealStop] — poprzedni przystanek z rozkładową
/// godziną PRZED danym numerem sekwencji. Używane do ustalenia, jaki odcinek
/// (szlak) skład właśnie przejechał po dotarciu do [beforeSequence] — patrz
/// SzlakTravelTimeService.
StopTime? previousRealStop(List<StopTime> stops, int beforeSequence) {
  final currentIndex = stops.indexWhere((s) => s.sequence == beforeSequence);
  if (currentIndex == -1) return null;
  for (var i = currentIndex - 1; i >= 0; i--) {
    if (stops[i].scheduledSeconds != null) return stops[i];
  }
  return null;
}
