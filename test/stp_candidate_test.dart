import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/widgets/stp_trip_picker.dart';

void main() {
  group('StpCandidate (F031 — ręczne dodanie osób bez numeru ewidencyjnego)', () {
    test('dwie różne osoby bez numeru NIE są równe i obie trafiają do zbioru', () {
      const kowalski = StpCandidate(name: 'Jan Kowalski', evidenceNumber: '');
      const nowak = StpCandidate(name: 'Anna Nowak', evidenceNumber: '');

      expect(kowalski == nowak, isFalse);
      final selected = <StpCandidate>{kowalski, nowak};
      expect(selected, hasLength(2));
      final candidates = <StpCandidate>[kowalski];
      expect(candidates.contains(nowak), isFalse);
    });

    test('ta sama osoba bez numeru dodana dwa razy to wciąż jeden wpis', () {
      const a = StpCandidate(name: 'Jan Kowalski', evidenceNumber: '');
      const b = StpCandidate(name: 'Jan Kowalski', evidenceNumber: '');
      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
      final selected = <StpCandidate>{};
      selected.addAll([a, b]);
      expect(selected, hasLength(1));
    });

    test('z numerem tożsamością pozostaje numer — literówka w nazwisku nie tworzy drugiej osoby', () {
      const fromRoster = StpCandidate(name: 'Jan Kowalski', evidenceNumber: '1234');
      const typed = StpCandidate(name: 'Jan Kowalsky', evidenceNumber: '1234');
      expect(fromRoster, equals(typed));
      expect(fromRoster.hashCode, typed.hashCode);
    });
  });
}
