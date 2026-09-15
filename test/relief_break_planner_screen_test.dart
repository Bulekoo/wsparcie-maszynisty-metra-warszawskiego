import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/relief_break.dart';
import 'package:maszynista_metra/models/train_order_swap.dart';
import 'package:maszynista_metra/screens/relief_break_planner_screen.dart';

ReliefObieg _fakeObieg(String id, {required int firstT, required double loops}) => ReliefObieg(
      id: id,
      type: ObiegType.full,
      events: [StationEvent(t: firstT, station: BreakStation.a1, dir: ReliefDir.mlociny)],
      firstT: firstT,
      lastT: firstT + 100,
      seqOrder: 0,
      loops: loops,
      lapSec: 5400,
      throughShift: false,
      shiftEntryT: firstT,
      cleaning: false,
    );

TrainOrderSwap _swap(String a, String b, {int at = 0}) => TrainOrderSwap(
      line: 'M1',
      confirmationDate: '2026-09-15',
      obiegA: a,
      obiegB: b,
      swappedAtSeconds: at,
      reporterId: 'u',
      reporterName: 'Test',
    );

void main() {
  test('applyOrderSwaps przenosi oś czasu między obiegami, zachowując ich id', () {
    final a = _fakeObieg('A', firstT: 100, loops: 3);
    final b = _fakeObieg('B', firstT: 200, loops: 4);
    final result = applyOrderSwaps([a, b], [_swap('A', 'B')]);
    final ra = result.firstWhere((o) => o.id == 'A');
    final rb = result.firstWhere((o) => o.id == 'B');
    // "A" zostaje "A" (tożsamość), ale jedzie wg osi czasu, która była "B".
    expect(ra.firstT, 200);
    expect(ra.loops, 4);
    expect(rb.firstT, 100);
    expect(rb.loops, 3);
  });

  test('bez zamian lista wraca bez zmian', () {
    final a = _fakeObieg('A', firstT: 100, loops: 3);
    final result = applyOrderSwaps([a], []);
    expect(result.single.firstT, 100);
  });

  test('zamiana z nieistniejącym obiegiem jest cicho pomijana (nie crashuje)', () {
    final a = _fakeObieg('A', firstT: 100, loops: 3);
    final result = applyOrderSwaps([a], [_swap('A', 'NIEISTNIEJE')]);
    expect(result.single.firstT, 100);
  });

  test('dwie zazębiające się zamiany stosowane w kolejności swappedAtSeconds', () {
    final a = _fakeObieg('A', firstT: 100, loops: 1);
    final b = _fakeObieg('B', firstT: 200, loops: 2);
    final c = _fakeObieg('C', firstT: 300, loops: 3);
    // Jak fizyczna zamiana miejsc: najpierw A<->B (100<->200), potem to,
    // co jest TERAZ pod B (100) <-> C (300) — końcowo A=200, B=300, C=100.
    final result = applyOrderSwaps([a, b, c], [_swap('B', 'C', at: 20), _swap('A', 'B', at: 10)]);
    expect(result.firstWhere((o) => o.id == 'A').firstT, 200);
    expect(result.firstWhere((o) => o.id == 'B').firstT, 300);
    expect(result.firstWhere((o) => o.id == 'C').firstT, 100);
  });
}
