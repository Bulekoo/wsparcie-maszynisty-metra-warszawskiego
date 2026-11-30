import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/data/repositories/shift_repository.dart';
import 'package:maszynista_metra/models/shift.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/services/relief_delay_estimate.dart';

/// Repozytorium, któremu odczyt wszystkich aktywnych służb pada — tak jak w
/// Firestore dla konta z grantem generatora, ale bez roli instruktora
/// (permission-denied), albo przy braku sieci.
class _ThrowingShiftRepository extends ShiftRepository {
  @override
  Future<List<Shift>> getAllActiveShifts({bool fromServer = false}) async => throw StateError('permission-denied');
}

class _FixedShiftRepository extends ShiftRepository {
  final List<Shift> shifts;
  _FixedShiftRepository(this.shifts);

  @override
  Future<List<Shift>> getAllActiveShifts({bool fromServer = false}) async => shifts;
}

Shift _shift(String line, List<int> deltas) => Shift(
      id: 'id-$line-${deltas.join('-')}',
      uid: 'u',
      driverName: 'X',
      role: StaffPosition.maszynista,
      lineId: 1,
      lineName: line,
      status: ShiftStatus.active,
      startedAt: DateTime(2026, 1, 1),
      departures: [
        for (final d in deltas) ShiftDeparture(stationName: 'A', actualLabel: '', deltaSeconds: d),
      ],
    );

void main() {
  test('gdy repozytorium rzuca, podpowiedź opóźnienia to bezpiecznie null (bez wyjątku)', () async {
    final result = await estimateLineDelayMinutes(_ThrowingShiftRepository(), lineName: 'M1');
    expect(result, isNull);
  });

  test('mediana ostatnich delt tylko ze służb danej linii, w minutach', () async {
    final repo = _FixedShiftRepository([
      _shift('M1', [0, 120]), // liczy się ostatnia delta: 2 min
      _shift('M1', [240]), // 4 min
      _shift('M1', [600]), // 10 min — odstająca, mediana ją ignoruje
      _shift('M2', [3000]), // inna linia
      _shift('M1', []), // bez potwierdzeń — pomijana
    ]);
    expect(await estimateLineDelayMinutes(repo, lineName: 'M1'), 4);
    expect(await estimateLineDelayMinutes(repo, lineName: 'M3'), isNull);
  });
}
