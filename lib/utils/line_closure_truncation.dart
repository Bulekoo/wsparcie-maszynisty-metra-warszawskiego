import '../models/line_closure.dart';
import '../models/station.dart';
import '../models/train_run.dart';

/// Skraca [run] do stacji nawrotowej najbliższej (ale wciąż po bezpiecznej
/// stronie) każdego aktywnego zamknięcia odcinka, które faktycznie leży na
/// jego trasie. Czysta logika — [lineStations] (kanoniczna, pełna kolejność
/// wg Station.sequence — NIE stationCodeNumber(), bo ma luki A12/A16, ani
/// StopTime.sequence, bo to numeracja tylko w obrębie jednego kursu) i
/// [turnbackStationCodes] muszą być już wczytane przez wywołującego (patrz
/// ScheduleRepository.getStations / turnback_stations.dart).
///
/// Granice zamknięcia ([LineClosure.fromStationCode]/[toStationCode]) same
/// w sobie zostają osiągalne — blokowany jest wyłącznie odcinek ŚCIŚLE
/// pomiędzy nimi. Gdy zamknięcie faktycznie leży na trasie kursu, ale po
/// bezpiecznej stronie nie ma ŻADNEJ stacji z nawrotem (nie powinno się
/// zdarzyć przy pełnej liście nawrotów), kurs zostaje bez zmian dla TEGO
/// zamknięcia — bezpieczniej pokazać pełną (nieaktualną) trasę niż urwaną
/// bez żadnego przystanku.
TrainRun applyLineClosureTruncation({
  required TrainRun run,
  required List<LineClosure> activeClosuresForLine,
  required List<Station> lineStations,
  required List<String> turnbackStationCodes,
}) {
  if (activeClosuresForLine.isEmpty || run.stopTimes.isEmpty) return run;

  final seqByCode = {for (final s in lineStations) s.code: s.sequence};
  final turnbackSeqs = turnbackStationCodes
      .map((code) => seqByCode[code])
      .whereType<int>()
      .toList();
  if (turnbackSeqs.isEmpty) return run;

  var result = run;
  for (final closure in activeClosuresForLine) {
    final fromSeq = seqByCode[closure.fromStationCode];
    final toSeq = seqByCode[closure.toStationCode];
    if (fromSeq == null || toSeq == null) continue;
    final loSeq = fromSeq < toSeq ? fromSeq : toSeq;
    final hiSeq = fromSeq < toSeq ? toSeq : fromSeq;

    final stops = result.stopTimes;
    if (stops.isEmpty) continue;
    final firstSeq = seqByCode[stops.first.stationCode];
    final lastSeq = seqByCode[stops.last.stationCode];
    if (firstSeq == null || lastSeq == null || firstSeq == lastSeq) continue;
    final ascending = firstSeq < lastSeq;

    final isBlocked = stops.any((s) {
      final seq = seqByCode[s.stationCode];
      return seq != null && seq > loSeq && seq < hiSeq;
    });
    if (!isBlocked) continue;

    final target = ascending
        ? turnbackSeqs.where((s) => s <= loSeq).fold<int?>(
            null,
            (best, s) => best == null || s > best ? s : best,
          )
        : turnbackSeqs.where((s) => s >= hiSeq).fold<int?>(
            null,
            (best, s) => best == null || s < best ? s : best,
          );
    if (target == null) continue;

    final truncatedStops = stops.where((s) {
      final seq = seqByCode[s.stationCode];
      if (seq == null) return true;
      return ascending ? seq <= target : seq >= target;
    }).toList();
    result = result.copyWith(stopTimes: truncatedStops);
  }
  return result;
}

/// Czy [stationCode] leży ŚCIŚLE wewnątrz któregoś z [activeClosuresForLine]
/// (czyli skład, który tam aktualnie stoi/jedzie, jest złapany W ŚRODKU
/// zamkniętego odcinka, a nie tylko dojeżdża do niego z bezpiecznej strony —
/// patrz [applyLineClosureTruncation]). Używane, żeby zatrzymać skład, który
/// zamknięcie zastało już w trakcie jazdy przez ten odcinek, zamiast pozwolić
/// mu jechać dalej do następnego (i tak już wyciętego z trasy) przystanku.
bool isStationBlockedByClosures({
  required String stationCode,
  required List<LineClosure> activeClosuresForLine,
  required List<Station> lineStations,
}) {
  if (activeClosuresForLine.isEmpty) return false;
  final seqByCode = {for (final s in lineStations) s.code: s.sequence};
  final stopSeq = seqByCode[stationCode];
  if (stopSeq == null) return false;
  for (final closure in activeClosuresForLine) {
    final fromSeq = seqByCode[closure.fromStationCode];
    final toSeq = seqByCode[closure.toStationCode];
    if (fromSeq == null || toSeq == null) continue;
    final loSeq = fromSeq < toSeq ? fromSeq : toSeq;
    final hiSeq = fromSeq < toSeq ? toSeq : fromSeq;
    if (stopSeq > loSeq && stopSeq < hiSeq) return true;
  }
  return false;
}
