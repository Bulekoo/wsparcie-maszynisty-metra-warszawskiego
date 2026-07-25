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
