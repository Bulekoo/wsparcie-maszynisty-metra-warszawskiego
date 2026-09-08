import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Materiał egzaminu nie jest już assetem aplikacji — leży w pakiecie funkcji
/// chmurowych i jest serwowany dopiero po zalogowaniu (patrz
/// ExamMaterialService), bo assety Fluttera trafiają do builda webowego i
/// dało się je pobrać bez logowania. Walidacja samych danych jest jednak
/// nadal potrzebna, więc czytamy je wprost z repozytorium.
const _dataDir = 'functions/exam_data';

Map<String, dynamic> _loadQuestions() {
  final file = File('$_dataDir/questions.json');
  expect(
    file.existsSync(),
    isTrue,
    reason: 'brak $_dataDir/questions.json — czy materiał nie został przypadkiem przeniesiony?',
  );
  return json.decode(file.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  test('questions.json wczytuje się i ma oczekiwaną strukturę', () {
    final questions = _loadQuestions()['questions'] as List;

    expect(questions, hasLength(343));

    final ids = <String>{};
    for (final q in questions) {
      final map = q as Map<String, dynamic>;
      expect(map['id'], isNotNull);
      ids.add(map['id'] as String);

      final content = map['content'] as List;
      expect(content, hasLength(3), reason: 'pytanie ${map['id']} powinno mieć 3 odpowiedzi');

      final correct = map['correct'] as int;
      expect(correct, inInclusiveRange(0, 2));

      final categories = map['category'] as List;
      expect(categories, isNotEmpty);
    }
    expect(ids, hasLength(343), reason: 'identyfikatory pytań powinny być unikalne');
  });

  test('każdy referencjonowany obrazek istnieje w pakiecie funkcji', () {
    final questions = _loadQuestions()['questions'] as List;

    final missing = <String>[];
    for (final q in questions) {
      final map = q as Map<String, dynamic>;
      final image = map['image'] as String?;
      if (image == null) continue;
      if (!File('$_dataDir/images/$image').existsSync()) {
        missing.add('${map['id']}: $image');
      }
    }
    expect(missing, isEmpty, reason: 'brakujące pliki obrazków: $missing');
  });

  test('materiał egzaminu NIE jest assetem aplikacji', () {
    // Zabezpieczenie przed cofnięciem zmiany: gdyby ktoś wrócił z materiałem
    // do assets/ albo dopisał go do pubspec.yaml, trafiłby znów do builda
    // webowego i byłby publicznie pobieralny bez logowania.
    expect(
      Directory('assets/exam_questions').existsSync(),
      isFalse,
      reason: 'materiał egzaminu wrócił do assets/ — będzie publiczny w buildzie webowym',
    );
    expect(
      File('pubspec.yaml').readAsStringSync().contains('exam_questions'),
      isFalse,
      reason: 'pubspec.yaml znów deklaruje materiał egzaminu jako asset',
    );
  });
}
