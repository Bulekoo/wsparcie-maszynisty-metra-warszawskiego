import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/utils/grafik_section_label.dart';

void main() {
  group('resolveGrafikSectionLabel (F067 — "Drużyna M1" to drużyna instruktorów)', () {
    test('etykieta z "Drużyna" i tokenem M1 to drużyna instruktorów, nie drużyna I', () {
      // Tak aplikacja sama podpisuje drużynę instruktorów na płachcie — więc
      // tak też wygląda ręcznie przygotowany JSON do importu.
      final r = resolveGrafikSectionLabel(line: 'M1', rawLabel: 'Drużyna M1');
      expect(r.id, 'M1');
      expect(r.label, 'Drużyna M1');
      expect(r.isReserve, isFalse);

      final r2 = resolveGrafikSectionLabel(line: 'M2', rawLabel: 'Linia 2 - Drużyna M2');
      expect(r2.id, 'M2');
    });

    test('zwykłe etykiety drużyn nadal rozwiązują się po numerze', () {
      expect(resolveGrafikSectionLabel(line: 'M1', rawLabel: 'Linia 1 - Drużyna 19').id, 'XIX');
      expect(resolveGrafikSectionLabel(line: 'M1', rawLabel: 'Drużyna: 4').id, 'IV');
      expect(resolveGrafikSectionLabel(line: 'M1', rawLabel: 'Drużyna nr 23').id, 'XXIII D23');
      expect(resolveGrafikSectionLabel(line: 'M1', rawLabel: 'drużyna 26').id, 'S-26');
    });

    test('sama nazwa linii bez słowa "Drużyna" to drużyna instruktorów, reszta to rezerwa', () {
      expect(resolveGrafikSectionLabel(line: 'M1', rawLabel: 'Linia 1 - M1').id, 'M1');
      expect(resolveGrafikSectionLabel(line: 'M1', rawLabel: 'Linia 1 - M I').id, 'M1');
      final reserve = resolveGrafikSectionLabel(line: 'M1', rawLabel: 'Rezerwa A11/A23');
      expect(reserve.isReserve, isTrue);
      expect(reserve.label, 'Rezerwa A11/A23');
      expect(resolveGrafikSectionLabel(line: 'M1', rawLabel: '').label, 'Rezerwa');
    });
  });
}
