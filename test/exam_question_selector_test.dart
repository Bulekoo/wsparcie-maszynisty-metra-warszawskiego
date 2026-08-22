import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/exam_question.dart';
import 'package:maszynista_metra/models/exam_session_config.dart';
import 'package:maszynista_metra/utils/exam_question_selector.dart';

ExamQuestion _q(String id, List<String> categories) => ExamQuestion(
      id: id,
      question: 'Pytanie $id',
      options: const ['A', 'B', 'C'],
      correctIndex: 0,
      categories: categories,
    );

void main() {
  group('drawWithoutReplacement', () {
    test('zwraca dokładnie żądaną liczbę bez duplikatów', () {
      final pool = List.generate(20, (i) => _q('q$i', const ['skoda']));
      final drawn = drawWithoutReplacement(pool, 5, random: Random(1));
      expect(drawn, hasLength(5));
      expect(drawn.map((q) => q.id).toSet(), hasLength(5));
    });

    test('przycina do rozmiaru puli zamiast rzucać wyjątkiem', () {
      final pool = List.generate(3, (i) => _q('q$i', const ['skoda']));
      final drawn = drawWithoutReplacement(pool, 10, random: Random(1));
      expect(drawn, hasLength(3));
    });
  });

  group('shuffleOptionOrder', () {
    test('daje permutację 0..n-1', () {
      final order = shuffleOptionOrder(3, random: Random(42));
      expect(order.toSet(), {0, 1, 2});
      expect(order, hasLength(3));
    });

    test('jest deterministyczna dla ziarna (nie flaky)', () {
      final a = shuffleOptionOrder(5, random: Random(7));
      final b = shuffleOptionOrder(5, random: Random(7));
      expect(a, equals(b));
    });
  });

  group('composeExamMode', () {
    late List<ExamQuestion> all;

    setUp(() {
      all = [
        ...List.generate(59, (i) => _q('syg$i', const ['sygnalizacja'])),
        ...List.generate(88, (i) => _q('ins$i', const ['instrukcja'])),
        ...List.generate(4, (i) => _q('bonus$i', const ['81'])),
        // pytanie należące jednocześnie do sygnalizacji i innej kategorii —
        // musi nadal liczyć się jako sygnalizacja, nie trafiać do puli "30".
        _q('mixed', const ['sygnalizacja', 'sop']),
      ];
    });

    test('dokładnie 40 pytań: 10 z sygnalizacji + 30 pozostałych, bez "81"', () {
      final drawn = composeExamMode(all, random: Random(5));
      expect(drawn, hasLength(40));

      final signalingCount =
          drawn.where((q) => q.categories.contains('sygnalizacja')).length;
      expect(signalingCount, 10);

      final bonusCount = drawn.where((q) => q.categories.contains('81')).length;
      expect(bonusCount, 0);

      final ids = drawn.map((q) => q.id).toSet();
      expect(ids, hasLength(40), reason: 'brak duplikatów');
    });

    test('pytanie wielokategoryjne "sygnalizacja"+inna liczy się jako sygnalizacja', () {
      // Uruchamiane wielokrotnie, żeby złapać ewentualne wycieki "mixed" do puli 30.
      for (var seed = 0; seed < 20; seed++) {
        final drawn = composeExamMode(all, random: Random(seed));
        final nonSignaling =
            drawn.where((q) => !q.categories.contains('sygnalizacja')).toList();
        expect(nonSignaling.any((q) => q.id == 'mixed'), isFalse);
      }
    });
  });

  group('composeWeakest', () {
    test('suma gwiazdek i trudnych, bez duplikatów, przycięta do cap', () {
      final all = List.generate(50, (i) => _q('q$i', const ['skoda']));
      final starred = {'q0', 'q1', 'q2'};
      final difficult = {'q2': true, 'q3': true, 'q4': false};
      final drawn = composeWeakest(all, starred, difficult, cap: 30, random: Random(3));
      // q0, q1, q2, q3 => 4 unikalnych kandydatów
      expect(drawn, hasLength(4));
      expect(drawn.map((q) => q.id).toSet(), {'q0', 'q1', 'q2', 'q3'});
    });

    test('przycina do cap, gdy kandydatów jest więcej', () {
      final all = List.generate(50, (i) => _q('q$i', const ['skoda']));
      final starred = all.map((q) => q.id).toSet();
      final drawn = composeWeakest(all, starred, const {}, cap: 10, random: Random(9));
      expect(drawn, hasLength(10));
    });
  });

  group('poolForConfig', () {
    final all = [
      _q('a', const ['skoda']),
      _q('b', const ['inspiro']),
      _q('c', const ['81']),
    ];

    test('puste categories i starredOnly=false => wszystko bez "81"', () {
      const config = ExamSessionConfig(mode: ExamSessionMode.custom);
      final pool = poolForConfig(all, config, const {});
      expect(pool.map((q) => q.id).toSet(), {'a', 'b'});
    });

    test('starredOnly=true => tylko gwiazdki, niezależnie od categories', () {
      const config = ExamSessionConfig(mode: ExamSessionMode.custom, starredOnly: true);
      final pool = poolForConfig(all, config, {'c'});
      expect(pool.map((q) => q.id).toSet(), {'c'});
    });

    test('categories => suma (unia) pasujących pytań', () {
      const config = ExamSessionConfig(
        mode: ExamSessionMode.custom,
        categories: ['skoda', '81'],
      );
      final pool = poolForConfig(all, config, const {});
      expect(pool.map((q) => q.id).toSet(), {'a', 'c'});
    });
  });
}
