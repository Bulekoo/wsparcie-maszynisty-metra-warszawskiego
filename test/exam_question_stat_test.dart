import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/exam_question_stat.dart';

void main() {
  test('dwa błędy z rzędu ustawiają difficult', () {
    var stat = const ExamQuestionStat();
    stat = stat.withResult(false);
    expect(stat.difficult, isFalse);
    stat = stat.withResult(false);
    expect(stat.difficult, isTrue);
    expect(stat.wrongStreak, 2);
  });

  test('dwie poprawne z rzędu zdejmują difficult', () {
    var stat = const ExamQuestionStat(difficult: true, wrongStreak: 2);
    stat = stat.withResult(true);
    expect(stat.difficult, isTrue, reason: 'pojedyncza poprawna odpowiedź nie zdejmuje flagi');
    stat = stat.withResult(true);
    expect(stat.difficult, isFalse);
    expect(stat.correctStreak, 2);
  });

  test('naprzemienne odpowiedzi nigdy nie ustawiają difficult', () {
    var stat = const ExamQuestionStat();
    for (var i = 0; i < 6; i++) {
      stat = stat.withResult(i.isEven);
      expect(stat.difficult, isFalse);
    }
  });

  test('błąd resetuje correctStreak, a poprawna resetuje wrongStreak', () {
    var stat = const ExamQuestionStat();
    stat = stat.withResult(true);
    expect(stat.correctStreak, 1);
    stat = stat.withResult(false);
    expect(stat.correctStreak, 0);
    expect(stat.wrongStreak, 1);
  });

  test('toMap/fromMap zachowują stan', () {
    const stat = ExamQuestionStat(
      correctCount: 3,
      wrongCount: 2,
      correctStreak: 1,
      wrongStreak: 0,
      difficult: true,
    );
    final restored = ExamQuestionStat.fromMap(stat.toMap());
    expect(restored.correctCount, 3);
    expect(restored.wrongCount, 2);
    expect(restored.correctStreak, 1);
    expect(restored.difficult, isTrue);
  });
}
