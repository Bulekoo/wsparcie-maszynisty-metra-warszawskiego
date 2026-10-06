import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/utils/start_shift_prefill.dart';

// Obiegi M1 w dzień powszedni — dokładnie tak, jak nazywa je rozkład.
const _m1Powszedni = [
  '1', '2', '3', '4', '5', '6', '7', '8', '9', '10', '11', '12', '13', //
  'D14', 'D15', 'D16', 'D17', 'D18', 'D19', 'D20', 'D21', 'D22', //
  'S23', 'S24', 'S25', 'S26', //
];

// M1 w niedzielę: szczytowych prawie nie ma, za to jest "RR01".
const _m1Niedziela = ['1', '2', '3', '4', '5', 'D14', 'D15', 'D16', 'S23', 'RR01'];

void main() {
  group('resolveRosterPrefill (F073 — baner tylko gdy faktycznie uzupełniono)', () {
    test('kod obiegu bez litery dopasowuje się dokładnie, z pociągiem', () {
      final r = resolveRosterPrefill(code: '01082', obiegNumbers: _m1Powszedni)!;
      expect(r.obiegNumber, '1');
      expect(r.trainNumber, '082');
      expect(r.isComplete, isTrue);
    });

    test('obieg "dodatkowy" z płachty (14) to D14 w rozkładzie — jedyny obieg o tym numerze', () {
      final r = resolveRosterPrefill(code: '14082', obiegNumbers: _m1Powszedni)!;
      expect(r.obiegNumber, 'D14');
      expect(r.isComplete, isTrue);
      expect(resolveRosterPrefill(code: '23100', obiegNumbers: _m1Powszedni)!.obiegNumber, 'S23');
    });

    test('obiegu, którego nie ma w rozkładzie dla tego typu dnia, NIE uzupełnia — wynik niekompletny', () {
      // Niedziela: obiegu 24 (S24) nie ma.
      final r = resolveRosterPrefill(code: '24100', obiegNumbers: _m1Niedziela)!;
      expect(r.obiegNumber, isNull);
      expect(r.trainNumber, '100');
      expect(r.isComplete, isFalse);
    });

    test('niejednoznaczna część liczbowa ("01" pasuje do "1" i "RR01") rozstrzyga się dokładnym dopasowaniem', () {
      expect(resolveRosterPrefill(code: '01082', obiegNumbers: _m1Niedziela)!.obiegNumber, '1');
      // A gdy dokładnego dopasowania nie ma i kandydatów jest dwóch — nic.
      expect(resolveRosterPrefill(code: '07082', obiegNumbers: ['D7', 'S7'])!.obiegNumber, isNull);
    });

    test('kod niepełny (nie 5 cyfr) to brak czegokolwiek do uzupełnienia', () {
      expect(resolveRosterPrefill(code: '14', obiegNumbers: _m1Powszedni), isNull);
      expect(resolveRosterPrefill(code: '', obiegNumbers: _m1Powszedni), isNull);
      expect(resolveRosterPrefill(code: '1408', obiegNumbers: _m1Powszedni), isNull);
    });
  });

  group('isStartShiftFormUntouched (F056 — płachta nie nadpisuje ręcznego wyboru)', () {
    test('pusty formularz wolno uzupełnić', () {
      expect(isStartShiftFormUntouched(lineId: null, obiegNumber: null, trainNumberText: ''), isTrue);
      expect(isStartShiftFormUntouched(lineId: null, obiegNumber: null, trainNumberText: '  '), isTrue);
    });

    test('każde dotknięcie formularza blokuje nadpisanie', () {
      expect(isStartShiftFormUntouched(lineId: 1, obiegNumber: null, trainNumberText: ''), isFalse);
      expect(isStartShiftFormUntouched(lineId: null, obiegNumber: '3', trainNumberText: ''), isFalse);
      expect(isStartShiftFormUntouched(lineId: null, obiegNumber: null, trainNumberText: '082'), isFalse);
    });
  });
}
