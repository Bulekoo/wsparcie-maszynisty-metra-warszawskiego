import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('assets/exam_questions/questions.json wczytuje się i ma oczekiwaną strukturę', () async {
    final raw = await rootBundle.loadString('assets/exam_questions/questions.json');
    final data = json.decode(raw) as Map<String, dynamic>;
    final questions = data['questions'] as List;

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

  test('każdy referencjonowany obrazek istnieje w assets/exam_questions/images/', () async {
    final raw = await rootBundle.loadString('assets/exam_questions/questions.json');
    final data = json.decode(raw) as Map<String, dynamic>;
    final questions = data['questions'] as List;

    final missing = <String>[];
    for (final q in questions) {
      final map = q as Map<String, dynamic>;
      final image = map['image'] as String?;
      if (image == null) continue;
      final file = File('assets/exam_questions/images/$image');
      if (!file.existsSync()) missing.add('${map['id']}: $image');
    }
    expect(missing, isEmpty, reason: 'brakujące pliki obrazków: $missing');
  });
}
