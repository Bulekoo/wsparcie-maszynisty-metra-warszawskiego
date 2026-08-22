import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/exam_answered_question.dart';
import 'package:maszynista_metra/models/exam_session_config.dart';
import 'package:maszynista_metra/models/exam_session_result.dart';

const _categories = {
  'q1': ['sygnalizacja'],
  'q2': ['instrukcja'],
  'q3': ['instrukcja'],
  'q4': ['instrukcja'],
};

List<String> _catsFor(String id) => _categories[id] ?? const [];

void main() {
  group('reguła zaliczenia z wetem za Sygnalizację', () {
    test(
      'jeden błąd z Sygnalizacji dyskwalifikuje wynik MIMO progu 75% — dokładnie tak, '
      'jak potwierdził użytkownik: "poprawne odpowiedzi z sygnalizacji muszą wynosić 100%"',
      () {
        final result = ExamSessionResult.compute(
          sessionId: 's1',
          config: const ExamSessionConfig(mode: ExamSessionMode.custom, questionCount: 4),
          answers: const [
            ExamAnsweredQuestion(questionId: 'q1', chosenIndex: 1, correct: false), // sygnalizacja, źle
            ExamAnsweredQuestion(questionId: 'q2', chosenIndex: 0, correct: true),
            ExamAnsweredQuestion(questionId: 'q3', chosenIndex: 0, correct: true),
            ExamAnsweredQuestion(questionId: 'q4', chosenIndex: 0, correct: true),
          ],
          categoriesForQuestion: _catsFor,
        );
        expect(result.percentage, 75, reason: 'sam wynik procentowy przekracza próg');
        expect(result.sygnalizacjaVeto, isTrue);
        expect(result.passed, isFalse, reason: 'weto ma pierwszeństwo przed progiem 75%');
      },
    );

    test('błędy TYLKO poza Sygnalizacją mogą się zdarzyć — liczy się wtedy sam próg 75%', () {
      final result = ExamSessionResult.compute(
        sessionId: 's2',
        config: const ExamSessionConfig(mode: ExamSessionMode.custom, questionCount: 4),
        answers: const [
          ExamAnsweredQuestion(questionId: 'q1', chosenIndex: 0, correct: true), // sygnalizacja, dobrze
          ExamAnsweredQuestion(questionId: 'q2', chosenIndex: 1, correct: false),
          ExamAnsweredQuestion(questionId: 'q3', chosenIndex: 0, correct: true),
          ExamAnsweredQuestion(questionId: 'q4', chosenIndex: 0, correct: true),
        ],
        categoriesForQuestion: _catsFor,
      );
      expect(result.percentage, 75);
      expect(result.sygnalizacjaVeto, isFalse);
      expect(result.passed, isTrue);
    });

    test('100% z Sygnalizacji wymagane — nawet gdy ogólny wynik jest wysoki, jeden błąd tam wystarczy', () {
      final result = ExamSessionResult.compute(
        sessionId: 's3',
        config: const ExamSessionConfig(mode: ExamSessionMode.exam, questionCount: 4),
        answers: const [
          ExamAnsweredQuestion(questionId: 'q1', chosenIndex: 1, correct: false),
          ExamAnsweredQuestion(questionId: 'q2', chosenIndex: 0, correct: true),
          ExamAnsweredQuestion(questionId: 'q3', chosenIndex: 0, correct: true),
          ExamAnsweredQuestion(questionId: 'q4', chosenIndex: 0, correct: true),
        ],
        categoriesForQuestion: _catsFor,
      );
      expect(result.percentage, 75);
      expect(result.passed, isFalse);
    });

    test('poniżej 75% nie zalicza nawet bez błędu z Sygnalizacji', () {
      final result = ExamSessionResult.compute(
        sessionId: 's4',
        config: const ExamSessionConfig(mode: ExamSessionMode.custom, questionCount: 4),
        answers: const [
          ExamAnsweredQuestion(questionId: 'q1', chosenIndex: 0, correct: true),
          ExamAnsweredQuestion(questionId: 'q2', chosenIndex: 1, correct: false),
          ExamAnsweredQuestion(questionId: 'q3', chosenIndex: 1, correct: false),
          ExamAnsweredQuestion(questionId: 'q4', chosenIndex: 0, correct: true),
        ],
        categoriesForQuestion: _catsFor,
      );
      expect(result.percentage, 50);
      expect(result.sygnalizacjaVeto, isFalse);
      expect(result.passed, isFalse);
    });

    test('same poprawne odpowiedzi => 100%, zaliczone', () {
      final result = ExamSessionResult.compute(
        sessionId: 's5',
        config: const ExamSessionConfig(mode: ExamSessionMode.custom, questionCount: 4),
        answers: const [
          ExamAnsweredQuestion(questionId: 'q1', chosenIndex: 0, correct: true),
          ExamAnsweredQuestion(questionId: 'q2', chosenIndex: 0, correct: true),
          ExamAnsweredQuestion(questionId: 'q3', chosenIndex: 0, correct: true),
          ExamAnsweredQuestion(questionId: 'q4', chosenIndex: 0, correct: true),
        ],
        categoriesForQuestion: _catsFor,
      );
      expect(result.percentage, 100);
      expect(result.passed, isTrue);
    });
  });
}
