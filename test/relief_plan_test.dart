import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/relief_break.dart';
import 'package:maszynista_metra/services/relief_engine.dart';
import 'package:maszynista_metra/services/relief_shift_window.dart';

BreakAssignment _a(String obiegId, {String? reserveId, int startT = 15 * 3600}) => BreakAssignment(
      obiegId: obiegId,
      station: BreakStation.a11,
      dir: ReliefDir.mlociny,
      startT: startT,
      kind: BreakKind.polowka,
      durationMin: 45,
      reserveId: reserveId,
      manual: true,
    );

ReliefObieg _obieg(String id) => ReliefObieg(
      id: id,
      type: ObiegType.full,
      events: [StationEvent(t: 15 * 3600, station: BreakStation.a1, dir: ReliefDir.mlociny)],
      firstT: 15 * 3600,
      lastT: 15 * 3600 + 100,
      seqOrder: 0,
      loops: 1,
      lapSec: 5400,
      throughShift: false,
      shiftEntryT: 15 * 3600,
      cleaning: false,
    );

void main() {
  group('F011 — edycja nie mutuje planu w miejscu', () {
    test('ręczna edycja na ReliefPlan.empty nie rzuca i daje plan z jednym przydziałem', () {
      final plan = ReliefPlan.empty.withObiegAssignments('S1', [_a('S1', reserveId: 'r1')]);
      expect(plan.assignments['S1'], hasLength(1));
      expect(plan.assignments['S1']!.single.reserveId, 'r1');
      expect(plan.unassigned, isEmpty);
      // Oryginał (const) zostaje nietknięty.
      expect(ReliefPlan.empty.assignments, isEmpty);
    });

    test('plan z planBreaks przy samych zablokowanych rezerwowych (const {}) da się edytować', () {
      final blocked = Reserve(id: 'r1', name: 'R', station: BreakStation.a11, blocked: true);
      final plan = planBreaks([_obieg('S1')], [blocked], opts: PlanOptions(window: BreakShiftWindow.shift2));
      expect(plan.unassigned, ['S1']);
      final edited = plan.withAssignment(_a('S1', reserveId: 'r1'));
      expect(edited.assignments['S1']!.single.reserveId, 'r1');
      expect(edited.unassigned, isEmpty);
      // Zgłoszenie szczytowca na planie "wszystko zablokowane" też nie rzuca.
      expect(() => plan.withoutReserve('r1'), returnsNormally);
    });

    test('wyczyszczenie przydziału zdejmuje obieg z planu i oddaje do unassigned', () {
      final plan = ReliefPlan.empty.withObiegAssignments('S1', [_a('S1', reserveId: 'r1')]);
      final cleared = plan.withObiegAssignments('S1', const []);
      expect(cleared.assignments.containsKey('S1'), isFalse);
      expect(cleared.unassigned, ['S1']);
      // Wejściowy plan niezmieniony.
      expect(plan.assignments['S1'], hasLength(1));
    });
  });

  group('F012 — placeholder BRAK a przydział szczytowca', () {
    final withBrak = ReliefPlan(
      assignments: {
        'S1': [_a('S1')], // placeholder z fallbackBrak (reserveId == null)
        'S2': [_a('S2', reserveId: 'r9')],
      },
      unassigned: const ['S1'],
    );

    test('przydział zastępuje placeholder — kafelek nie jest już BRAK +1', () {
      final plan = withBrak.withAssignment(_a('S1', reserveId: 'peak1'));
      final list = plan.assignments['S1']!;
      expect(list, hasLength(1));
      expect(list.single.reserveId, 'peak1');
      expect(list.any((a) => a.reserveId == null), isFalse);
      expect(plan.unassigned, isEmpty);
      // Cudzy obieg nietknięty.
      expect(plan.assignments['S2']!.single.reserveId, 'r9');
    });

    test('cofnięcie przydziału zostawiającego tylko placeholder oddaje obieg do unassigned', () {
      final plan = ReliefPlan(
        assignments: {
          'S1': [_a('S1'), _a('S1', reserveId: 'peak1', startT: 16 * 3600)],
        },
        unassigned: const [],
      );
      final reverted = plan.withoutReserve('peak1');
      expect(reverted.unassigned, ['S1']);
      expect(reverted.assignments['S1']!.every((a) => a.reserveId == null), isTrue);
    });

    test('cofnięcie przydziału zostawiającego nic oddaje obieg do unassigned', () {
      final plan = withBrak.withAssignment(_a('S1', reserveId: 'peak1'));
      final reverted = plan.withoutReserve('peak1');
      expect(reverted.assignments.containsKey('S1'), isFalse);
      expect(reverted.unassigned, ['S1']);
      // Nie dubluje wpisu, gdy obieg już tam był.
      expect(reverted.withoutReserve('peak1').unassigned, ['S1']);
      // Cudzy przydział zostaje.
      expect(reverted.assignments['S2']!.single.reserveId, 'r9');
    });

    test('cofnięcie rusza WYŁĄCZNIE wpisy danego rezerwowego, inne na tym obiegu zostają obsadzone', () {
      final plan = ReliefPlan(
        assignments: {
          'S1': [_a('S1', reserveId: 'r1'), _a('S1', reserveId: 'peak1', startT: 17 * 3600)],
        },
        unassigned: const [],
      );
      final reverted = plan.withoutReserve('peak1');
      expect(reverted.assignments['S1']!.single.reserveId, 'r1');
      expect(reverted.unassigned, isEmpty);
    });
  });

  group('F048 — edycja jednej z kilku przerw obiegu (R16) nie kasuje pozostałych', () {
    final two = [
      _a('3', reserveId: 'kowalski', startT: 9 * 3600 + 10 * 60),
      _a('3', reserveId: 'nowak', startT: 12 * 3600 + 40 * 60),
    ];

    test('podmiana wpisu nr 0 zostawia wpis nr 1 nietknięty', () {
      final plan = ReliefPlan.empty.withObiegAssignments('3', two);
      final edited = plan.withObiegAssignmentReplaced('3', 0, _a('3', reserveId: 'wisniewski', startT: 9 * 3600));
      expect(edited.assignments['3'], hasLength(2));
      expect(edited.assignments['3']![0].reserveId, 'wisniewski');
      expect(edited.assignments['3']![1].reserveId, 'nowak', reason: 'druga przerwa (Nowak) nie może zniknąć');
      expect(edited.unassigned, isEmpty);
      // Oryginał nietknięty (plan jest niemutowalny).
      expect(plan.assignments['3']![0].reserveId, 'kowalski');
    });

    test('indeks poza listą dopisuje nową, dodatkową przerwę', () {
      final plan = ReliefPlan.empty.withObiegAssignments('3', [two[0]]);
      final edited = plan.withObiegAssignmentReplaced('3', 1, two[1]);
      expect(edited.assignments['3']!.map((a) => a.reserveId), ['kowalski', 'nowak']);
    });

    test('usunięcie wpisu nr 0 zostawia wpis nr 1, obieg nadal obsadzony', () {
      final plan = ReliefPlan.empty.withObiegAssignments('3', two);
      final edited = plan.withObiegAssignmentRemoved('3', 0);
      expect(edited.assignments['3']!.single.reserveId, 'nowak');
      expect(edited.unassigned, isEmpty);
    });

    test('usunięcie jedynego wpisu oddaje obieg do unassigned; indeks poza listą nic nie zmienia', () {
      final plan = ReliefPlan.empty.withObiegAssignments('3', [two[0]]);
      expect(plan.withObiegAssignmentRemoved('3', 0).unassigned, contains('3'));
      expect(plan.withObiegAssignmentRemoved('3', 5).assignments['3'], hasLength(1));
    });
  });
}
