import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/line_closure.dart';
import 'package:maszynista_metra/models/station.dart';
import 'package:maszynista_metra/models/stop_time.dart';
import 'package:maszynista_metra/models/train_run.dart';
import 'package:maszynista_metra/utils/line_closure_truncation.dart';
import 'package:maszynista_metra/utils/turnback_stations.dart';

// M1: 21 kodów, bez A12 i A16 — sequence to pozycja na linii, nie numer.
const _codes = [
  'A1', 'A2', 'A3', 'A4', 'A5', 'A6', 'A7', 'A8', 'A9', 'A10', 'A11', 'A13', 'A14', 'A15', 'A17', 'A18', 'A19', 'A20', 'A21', 'A22', 'A23', //
];

final _stations = [
  for (var i = 0; i < _codes.length; i++) Station(lineId: 1, code: _codes[i], name: _codes[i], sequence: i + 1),
];

final _turnbacks = turnbackStationsForLine('M1');

TrainRun _run(List<String> codes) => TrainRun(
      id: 7,
      lineId: 1,
      dayType: 'powszedni',
      obiegNumber: '3',
      startSeconds: 5 * 3600,
      stopTimes: [
        for (var i = 0; i < codes.length; i++)
          StopTime(runId: 7, sequence: i + 1, stationCode: codes[i], scheduledSeconds: 5 * 3600 + i * 120),
      ],
    );

LineClosure _closure(String from, String to) => LineClosure(
      id: '$from-$to',
      line: 'M1',
      fromStationCode: from,
      toStationCode: to,
      createdByUid: 'u',
      createdByName: 'Instruktor',
      createdAt: DateTime(2026, 10, 1),
    );

List<String> _codesOf(TrainRun run) => run.stopTimes.map((s) => s.stationCode).toList();

void main() {
  final north = _run(_codes);
  final south = _run(_codes.reversed.toList());

  group('zamknięcie jednego szlaku (sąsiednie stacje)', () {
    test('kurs na północ jest skracany do nawrotu przed zamkniętym szlakiem', () {
      // A5–A6: żadnej stacji "wewnątrz" — stary warunek nigdy nie skracał.
      final result = applyLineClosureTruncation(
        run: north,
        activeClosuresForLine: [_closure('A5', 'A6')],
        lineStations: _stations,
        turnbackStationCodes: _turnbacks,
      );
      expect(_codesOf(result), ['A1', 'A2', 'A3', 'A4']);
    });

    test('kurs na południe jest skracany do nawrotu za zamkniętym szlakiem', () {
      final result = applyLineClosureTruncation(
        run: south,
        activeClosuresForLine: [_closure('A6', 'A5')],
        lineStations: _stations,
        turnbackStationCodes: _turnbacks,
      );
      expect(_codesOf(result).last, 'A7');
      expect(_codesOf(result), isNot(contains('A6')));
    });

    test('kurs kończący się na bliższej granicy zamknięcia nie przejeżdża szlaku — bez zmian', () {
      final short = _run(['A1', 'A2', 'A3', 'A4', 'A5']);
      final result = applyLineClosureTruncation(
        run: short,
        activeClosuresForLine: [_closure('A5', 'A6')],
        lineStations: _stations,
        turnbackStationCodes: _turnbacks,
      );
      expect(_codesOf(result), _codesOf(short));
    });
  });

  group('zamknięcie z wieloma stacjami w środku (dotychczasowe zachowanie)', () {
    test('skraca do nawrotu przed zamknięciem', () {
      final result = applyLineClosureTruncation(
        run: north,
        activeClosuresForLine: [_closure('A9', 'A11')],
        lineStations: _stations,
        turnbackStationCodes: _turnbacks,
      );
      expect(_codesOf(result).last, 'A7');
    });

    test('bez stacji z nawrotem po bezpiecznej stronie kurs zostaje nietknięty', () {
      final result = applyLineClosureTruncation(
        run: north,
        activeClosuresForLine: [_closure('A2', 'A4')],
        lineStations: _stations,
        turnbackStationCodes: const ['A23'],
      );
      expect(_codesOf(result), _codes);
    });
  });

  group('zamknięcie za składem (currentStationCode)', () {
    test('skład, który już minął zamknięcie, jedzie dalej pełną trasą', () {
      // Zgłoszenie A9–A11, gdy skład stoi na A15: bez tego kurs obcinał się
      // do A7, bieżący przystanek znikał z listy, a potwierdzenie
      // przeskakiwało na pierwszy przystanek KOLEJNEGO kursu.
      final result = applyLineClosureTruncation(
        run: north,
        activeClosuresForLine: [_closure('A9', 'A11')],
        lineStations: _stations,
        turnbackStationCodes: _turnbacks,
        currentStationCode: 'A15',
      );
      expect(_codesOf(result), _codes);
    });

    test('skład dokładnie na dalszej granicy zamknięcia też jest już za nim', () {
      final result = applyLineClosureTruncation(
        run: north,
        activeClosuresForLine: [_closure('A9', 'A11')],
        lineStations: _stations,
        turnbackStationCodes: _turnbacks,
        currentStationCode: 'A11',
      );
      expect(_codesOf(result), _codes);
    });

    test('skład przed zamknięciem nadal jest zatrzymywany na nawrocie', () {
      final result = applyLineClosureTruncation(
        run: north,
        activeClosuresForLine: [_closure('A9', 'A11')],
        lineStations: _stations,
        turnbackStationCodes: _turnbacks,
        currentStationCode: 'A5',
      );
      expect(_codesOf(result).last, 'A7');
    });

    test('kierunek południowy: zamknięcie za składem (wyżej na linii) jest pomijane', () {
      final result = applyLineClosureTruncation(
        run: south,
        activeClosuresForLine: [_closure('A18', 'A20')],
        lineStations: _stations,
        turnbackStationCodes: _turnbacks,
        currentStationCode: 'A13',
      );
      expect(_codesOf(result), _codes.reversed.toList());
    });

    test('jedno zamknięcie za składem, drugie przed — skraca tylko to przed', () {
      final result = applyLineClosureTruncation(
        run: north,
        activeClosuresForLine: [_closure('A2', 'A4'), _closure('A18', 'A20')],
        lineStations: _stations,
        turnbackStationCodes: _turnbacks,
        currentStationCode: 'A8',
      );
      expect(_codesOf(result).first, 'A1');
      expect(_codesOf(result).last, 'A18');
    });
  });

  group('isStationBlockedByClosures', () {
    test('blokuje tylko stację ściśle wewnątrz zamknięcia', () {
      final closures = [_closure('A9', 'A11')];
      expect(isStationBlockedByClosures(stationCode: 'A10', activeClosuresForLine: closures, lineStations: _stations), isTrue);
      expect(isStationBlockedByClosures(stationCode: 'A9', activeClosuresForLine: closures, lineStations: _stations), isFalse);
      expect(isStationBlockedByClosures(stationCode: 'A11', activeClosuresForLine: closures, lineStations: _stations), isFalse);
    });
  });
}
