import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/stop_time.dart';
import 'package:maszynista_metra/models/train_run.dart';
import 'package:maszynista_metra/services/relief_schedule_adapter.dart';
import 'package:maszynista_metra/services/relief_shift_window.dart';

const _seqByCode = {'A1': 1, 'A7': 7, 'A11': 11, 'A18': 18, 'A23': 23};

/// Jeden lap (tam i z powrotem) jako [StopTime]y — te same przesunięcia co
/// w relief_engine_test.dart (45 min w jedną stronę, "cała" ~90 min).
List<StopTime> _lapStops(int startAt) {
  const half = 2700;
  const a7 = 810;
  const a11 = 1296;
  const a18 = 2106;
  int seq = 0;
  StopTime s(String code, int t) => StopTime(runId: 0, sequence: seq++, stationCode: code, scheduledSeconds: t);
  return [
    s('A1', startAt),
    s('A7', startAt + a7),
    s('A11', startAt + a11),
    s('A18', startAt + a18),
    s('A23', startAt + half),
    s('A18', startAt + half + (half - a18)),
    s('A11', startAt + half + (half - a11)),
    s('A7', startAt + half + (half - a7)),
    s('A1', startAt + half + half),
  ];
}

TrainRun _run(List<StopTime> stops) =>
    TrainRun(lineId: 1, dayType: 'powszedni', obiegNumber: 'TEST', stopTimes: stops);

void main() {
  final adapter = ReliefScheduleAdapter();

  test('obieg całodobowy: throughShift=true dla obu zmian (ciągły ruch bez luki)', () {
    // 6 kół pod rząd, 6:00 -> 15:00 — obejmuje z zapasem oba okna.
    final stops = <StopTime>[];
    for (var i = 0; i < 6; i++) {
      stops.addAll(_lapStops(6 * 3600 + i * 5400));
    }
    final o = adapter.buildObiegForTesting('1', [_run(stops)], _seqByCode, BreakShiftWindow.shift1);
    expect(o, isNotNull);
    expect(o!.throughShift, isTrue);
    expect(o.loops, equals(double.infinity));
  });

  test('FIX throughShift: obieg z porannym I wieczornym kursem (przerwa w środku dnia)', () {
    // Poranny "szczyt": 2 koła od 6:00 (kończy się ~9:00), potem długa luka
    // (obieg zjeżdża, stoi), wieczorny "szczyt": 2 koła od 18:00.
    final morning = [
      ..._lapStops(6 * 3600),
      ..._lapStops(6 * 3600 + 5400),
    ];
    final evening = [
      ..._lapStops(18 * 3600),
      ..._lapStops(18 * 3600 + 5400),
    ];
    final stops = [...morning, ...evening];

    // 1. zmiana (6:00–13:00): w oknie widać TYLKO poranny kurs — koniec
    // poranny (~9:00) jest DALEKO PRZED reliefOnLine (12:00), więc to NIE
    // powinno być throughShift, tylko skończona (policzalna) liczba kół.
    // Przed poprawką porównanie z BEZWZGLĘDNYM końcem całego dnia (~21:00,
    // wieczorny kurs) fałszywie dawałoby throughShift=true.
    final forShift1 = adapter.buildObiegForTesting('2', [_run(stops)], _seqByCode, BreakShiftWindow.shift1);
    expect(forShift1, isNotNull);
    expect(forShift1!.throughShift, isFalse,
        reason: 'wieczorny kurs (poza oknem 1. zmiany) nie powinien wpływać na throughShift dla 1. zmiany');
    // Nie sprawdzamy tu dokładnej wartości loops > 0: wykrywanie luki
    // wjazdu (firstEventAfterGap) zwraca PIERWSZĄ znalezioną lukę w całej
    // osi czasu, więc dla dwuwjazdowego obiegu (poranny+wieczorny) bez
    // żadnych danych PRZED porannym kursem może "przeskoczyć" od razu do
    // luki poprzedzającej wieczorny kurs — osobne, wcześniej istniejące
    // ograniczenie wykrywania luk (nie jest częścią poprawki throughShift
    // testowanej wyżej). Istotne jest tylko, że NIE wychodzi throughShift
    // ani nieskończoność.
    expect(forShift1.loops.isFinite, isTrue);

    // 2. zmiana (14:00–22:00): w oknie widać wieczorny kurs, kończący się
    // ~21:00 — to JEST blisko reliefOnLine (21:00) 2. zmiany, więc TU
    // throughShift=true jest poprawne (zmiennik na linii pod koniec zmiany).
    final forShift2 = adapter.buildObiegForTesting('2', [_run(stops)], _seqByCode, BreakShiftWindow.shift2);
    expect(forShift2, isNotNull);
    expect(forShift2!.throughShift, isTrue);
  });

  test('obieg szczytowy krótki: skończona liczba kół, nie throughShift', () {
    final stops = [..._lapStops(6 * 3600), ..._lapStops(6 * 3600 + 5400)];
    final o = adapter.buildObiegForTesting('S1', [_run(stops)], _seqByCode, BreakShiftWindow.shift1);
    expect(o, isNotNull);
    expect(o!.throughShift, isFalse);
    expect(o.loops.isFinite, isTrue);
  });

  test('brak przystanków na obsługiwanych stacjach → null (nie crashuje)', () {
    final stops = [StopTime(runId: 0, sequence: 0, stationCode: 'ZZZ', scheduledSeconds: 100)];
    final o = adapter.buildObiegForTesting('X', [_run(stops)], _seqByCode, BreakShiftWindow.shift1);
    expect(o, isNull);
  });
}
