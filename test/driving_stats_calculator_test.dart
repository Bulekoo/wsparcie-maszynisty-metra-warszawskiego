import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/metro_line_geometry.dart';
import 'package:maszynista_metra/models/shift.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/utils/driving_stats_calculator.dart';

MetroLineGeometry _geometry(String line, Map<String, double> distByName) => MetroLineGeometry(
      line: line,
      shape: const [],
      stations: distByName.entries
          .map((e) => MetroGeometryStation(name: e.key, lat: 0, lon: 0, distKm: e.value))
          .toList(),
    );

ShiftDeparture _dep(String station, {int deltaSeconds = 0}) => ShiftDeparture(
      stationName: station,
      actualLabel: '12:00',
      deltaSeconds: deltaSeconds,
    );

// Domyślna wartość endedAt musi być osobnym stałym obiektem (nie ?? w
// ciele funkcji), bo testy muszą móc jawnie przekazać `endedAt: null`, żeby
// zasymulować służbę w trakcie — a `param ?? default` nie odróżnia braku
// argumentu od jawnie podanego null.
final _defaultEndedAt = DateTime(2026, 1, 1, 8);

Shift _shift({
  required String id,
  required String lineName,
  required List<ShiftDeparture> departures,
  String? trainNumber,
  Object? endedAt = _sentinel,
}) =>
    Shift(
      id: id,
      uid: 'u1',
      driverName: 'Test',
      role: StaffPosition.maszynista,
      lineId: 1,
      lineName: lineName,
      trainNumber: trainNumber,
      status: ShiftStatus.ended,
      startedAt: DateTime(2026, 1, 1),
      endedAt: identical(endedAt, _sentinel) ? _defaultEndedAt : endedAt as DateTime?,
      departures: departures,
    );

const _sentinel = Object();

void main() {
  final m1 = _geometry('m1', {'Kabaty': 0, 'Natolin': 1.2, 'Wilanowska': 2.5, 'Ursynów': 3.9});
  final m2 = _geometry('m2', {'Rondo Daszyńskiego': 0, 'Rondo ONZ': 1.5, 'Świętokrzyska': 2.8});
  final geometryByLine = {'m1': m1, 'm2': m2};

  test('pusta lista służb daje wynik zerowy, nie null', () {
    final result = computeDrivingStats(
      shifts: const [],
      geometryByLine: geometryByLine,
      modelGroupByTrainNumber: const {},
    );
    expect(result.totalShifts, 0);
    expect(result.totalKm, 0);
    expect(result.onTimePercentage, 0);
  });

  test('sumuje km po kolejnych odcinkach jednej służby i dzieli po liniach', () {
    final shift = _shift(
      id: 's1',
      lineName: 'M1',
      departures: [_dep('Kabaty'), _dep('Natolin'), _dep('Wilanowska')],
    );
    final result = computeDrivingStats(
      shifts: [shift],
      geometryByLine: geometryByLine,
      modelGroupByTrainNumber: const {},
    );
    expect(result.totalKm, closeTo(2.5, 1e-9));
    expect(result.kmByLine['M1'], closeTo(2.5, 1e-9));
    expect(result.kmByLine.containsKey('M2'), isFalse);
  });

  test('sumuje km z wielu służb naraz', () {
    final shifts = [
      _shift(id: 's1', lineName: 'M1', departures: [_dep('Kabaty'), _dep('Natolin')]),
      _shift(
        id: 's2',
        lineName: 'M2',
        departures: [_dep('Rondo Daszyńskiego'), _dep('Rondo ONZ'), _dep('Świętokrzyska')],
      ),
    ];
    final result = computeDrivingStats(
      shifts: shifts,
      geometryByLine: geometryByLine,
      modelGroupByTrainNumber: const {},
    );
    expect(result.totalKm, closeTo(1.2 + 2.8, 1e-9));
    expect(result.kmByLine['M1'], closeTo(1.2, 1e-9));
    expect(result.kmByLine['M2'], closeTo(2.8, 1e-9));
  });

  test('odcinek z niedopasowaną nazwą stacji jest pomijany, reszta liczy się dalej', () {
    final shift = _shift(
      id: 's1',
      lineName: 'M1',
      departures: [_dep('Kabaty'), _dep('Nieistniejąca stacja'), _dep('Wilanowska')],
    );
    final result = computeDrivingStats(
      shifts: [shift],
      geometryByLine: geometryByLine,
      modelGroupByTrainNumber: const {},
    );
    // Oba odcinki dotykające "Nieistniejąca stacja" są pomijane (Kabaty->? i
    // ?->Wilanowska), więc suma to 0 — ale wywołanie nie rzuca wyjątku.
    expect(result.totalKm, 0);
    expect(result.totalShifts, 1);
  });

  test('służba w trakcie (endedAt == null) nie liczy się do statystyk', () {
    final shift = _shift(
      id: 's1',
      lineName: 'M1',
      departures: [_dep('Kabaty'), _dep('Natolin')],
      endedAt: null,
    );
    final result = computeDrivingStats(
      shifts: [shift],
      geometryByLine: geometryByLine,
      modelGroupByTrainNumber: const {},
    );
    expect(result.totalShifts, 0);
    expect(result.totalKm, 0);
  });

  test('brak geometrii dla danej linii pomija dystans, ale liczy resztę statystyk', () {
    final shift = _shift(
      id: 's1',
      lineName: 'M3',
      departures: [_dep('X'), _dep('Y', deltaSeconds: 10)],
    );
    final result = computeDrivingStats(
      shifts: [shift],
      geometryByLine: geometryByLine,
      modelGroupByTrainNumber: const {},
    );
    expect(result.totalKm, 0);
    expect(result.totalShifts, 1);
    expect(result.totalDepartures, 2);
  });

  group('punktualność', () {
    test('liczy odsetek odjazdów w progu +-30s włącznie z granicą', () {
      final shift = _shift(
        id: 's1',
        lineName: 'M1',
        departures: [
          _dep('Kabaty', deltaSeconds: 30), // na granicy => na czas
          _dep('Natolin', deltaSeconds: -30), // na granicy => na czas
          _dep('Wilanowska', deltaSeconds: 31), // poza progiem
          _dep('Ursynów', deltaSeconds: 0),
        ],
      );
      final result = computeDrivingStats(
        shifts: [shift],
        geometryByLine: geometryByLine,
        modelGroupByTrainNumber: const {},
      );
      expect(result.totalDepartures, 4);
      expect(result.onTimePercentage, closeTo(75, 1e-9));
    });
  });

  group('najczęściej prowadzony pojazd', () {
    test('wybiera model o największej liczbie służb, ignoruje nierozpoznane numery', () {
      final shifts = [
        _shift(id: 's1', lineName: 'M1', departures: const [], trainNumber: '101'),
        _shift(id: 's2', lineName: 'M1', departures: const [], trainNumber: '102'),
        _shift(id: 's3', lineName: 'M1', departures: const [], trainNumber: '999'), // nieznany
        _shift(id: 's4', lineName: 'M1', departures: const [], trainNumber: null), // brak numeru
      ];
      final result = computeDrivingStats(
        shifts: shifts,
        geometryByLine: geometryByLine,
        modelGroupByTrainNumber: {'101': 'siemens', '102': 'siemens', '999': null},
      );
      expect(result.mostDrivenModelGroup, 'siemens');
      expect(result.mostDrivenModelGroupCount, 2);
    });

    test('brak żadnego rozpoznanego pojazdu daje null, nie wyjątek', () {
      final shift = _shift(id: 's1', lineName: 'M1', departures: const []);
      final result = computeDrivingStats(
        shifts: [shift],
        geometryByLine: geometryByLine,
        modelGroupByTrainNumber: const {},
      );
      expect(result.mostDrivenModelGroup, isNull);
      expect(result.mostDrivenModelGroupCount, 0);
    });
  });
}
