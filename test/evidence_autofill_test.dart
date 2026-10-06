import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/utils/evidence_autofill.dart';

void main() {
  group('EvidenceAutofill (F051 — autouzupełnianie po numerze ewidencyjnym)', () {
    test('ręczna korekta numeru na kogoś spoza spisu czyści cudzy numer maszynisty', () {
      final tracker = EvidenceAutofill();
      // Wybór z podpowiedzi: Nowak Jan, nr ew. 1234, nr M-sty 045.
      var step = tracker.onEvidenceChanged(
        currentName: 'Nowak Jan',
        matchedName: 'Nowak Jan',
        matchedDriverNumber: '045',
      );
      expect(step.driverNumber, '045');

      // Instruktor poprawia nazwisko ręcznie, potem numer na 5678 (nie ma go
      // w spisie) — numer prawa kierowania Nowaka NIE może zostać.
      step = tracker.onEvidenceChanged(
        currentName: 'Kowalski Piotr',
        matchedName: null,
        matchedDriverNumber: null,
      );
      expect(step.driverNumber, '');
      // Ręcznie poprawionego nazwiska nie ruszamy.
      expect(step.name, isNull);
    });

    test('nazwisko wpisane ręcznie wraca, gdy pośredni ciąg cyfr przestaje pasować', () {
      final tracker = EvidenceAutofill();
      // Instruktor wpisał nazwisko, a potem wpisuje numer 5678 cyfra po
      // cyfrze; "56" to w spisie czyjś (krótki) numer.
      var step = tracker.onEvidenceChanged(
        currentName: 'Kowalski Piotr',
        matchedName: 'Inny Maszynista',
        matchedDriverNumber: '111',
      );
      expect(step.name, 'Inny Maszynista');
      expect(step.driverNumber, '111');

      step = tracker.onEvidenceChanged(
        currentName: 'Inny Maszynista',
        matchedName: null,
        matchedDriverNumber: null,
      );
      expect(step.name, 'Kowalski Piotr');
      expect(step.driverNumber, '');
    });

    test('typowy przebieg: numer pierwszy, nazwisko ze spisu; literówka czyści, poprawka przywraca', () {
      final tracker = EvidenceAutofill();
      var step = tracker.onEvidenceChanged(currentName: '', matchedName: 'Nowak Jan', matchedDriverNumber: '045');
      expect(step.name, 'Nowak Jan');

      step = tracker.onEvidenceChanged(currentName: 'Nowak Jan', matchedName: null, matchedDriverNumber: null);
      expect(step.name, '');
      expect(step.driverNumber, '');

      step = tracker.onEvidenceChanged(currentName: '', matchedName: 'Nowak Jan', matchedDriverNumber: '045');
      expect(step.name, 'Nowak Jan');
      expect(step.driverNumber, '045');
    });

    test('nazwisko zmienione ręcznie PO podstawieniu nie jest cofane do stanu sprzed podstawienia', () {
      final tracker = EvidenceAutofill();
      tracker.onEvidenceChanged(currentName: 'now', matchedName: 'Nowak Jan', matchedDriverNumber: '045');
      // Instruktor dopisał coś do nazwiska, potem zmienił numer na nieznany.
      final step = tracker.onEvidenceChanged(
        currentName: 'Nowak Jan (kursant)',
        matchedName: null,
        matchedDriverNumber: null,
      );
      expect(step.name, isNull);
      expect(step.driverNumber, '');
    });
  });
}
