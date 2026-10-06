import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/utils/roster_codes.dart';

void main() {
  group('F006 — combineObiegTrain (tabelka: osobne pola obiegu i pociągu)', () {
    test('pusty obieg + wpisany pociąg daje placeholder XX, nie kod czytany jako obieg 12 / pociąg 3', () {
      final code = combineObiegTrain('', '123');
      expect(code, 'XX123');
      expect(obiegPart(code), 'XX');
      expect(trainPart(code), '123');
    });

    test('dopełnia zerami obieg do 2 i pociąg do 3 znaków', () {
      expect(combineObiegTrain('1', '82'), '01082');
      expect(combineObiegTrain(' 7 ', ' 5 '), '07005');
    });

    test('sam obieg (bez pociągu) zostaje samym obiegiem; oba puste dają pusty kod', () {
      expect(combineObiegTrain('7', ''), '07');
      expect(combineObiegTrain('', ''), '');
    });
  });

  group('F062 — normalizeObiegTrainInput (dialog z jednym polem "Kod")', () {
    test('pełny kod 5 znaków przechodzi bez zmian', () {
      expect(normalizeObiegTrainInput('01082'), '01082');
      expect(normalizeObiegTrainInput(' 01082 '), '01082');
      expect(normalizeObiegTrainInput('xx082'), 'XX082');
    });

    test('obieg i pociąg rozdzielone odstępem są dopełniane zerami', () {
      expect(normalizeObiegTrainInput('1 82'), '01082');
      expect(normalizeObiegTrainInput('01 082'), '01082');
      expect(normalizeObiegTrainInput('XX 82'), 'XX082');
    });

    test('sam obieg dopełnia się do 2 znaków; pusty wpis kasuje kod', () {
      expect(normalizeObiegTrainInput('7'), '07');
      expect(normalizeObiegTrainInput('07'), '07');
      expect(normalizeObiegTrainInput('XX'), 'XX');
      expect(normalizeObiegTrainInput('   '), '');
    });

    test('niejednoznaczny wpis bez wiodącego zera jest odrzucany zamiast cięty na obieg 10 / pociąg 82', () {
      expect(normalizeObiegTrainInput('1082'), isNull);
      expect(normalizeObiegTrainInput('182'), isNull);
    });

    test('śmieci są odrzucane', () {
      expect(normalizeObiegTrainInput('010823'), isNull);
      expect(normalizeObiegTrainInput('1 2 3'), isNull);
      expect(normalizeObiegTrainInput('ab 123'), isNull);
      expect(normalizeObiegTrainInput('01 1234'), isNull);
    });
  });
}
