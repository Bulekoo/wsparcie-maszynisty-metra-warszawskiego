import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/exam_question.dart';
import 'package:maszynista_metra/models/exam_quiz_item.dart';
import 'package:maszynista_metra/models/exam_session_config.dart';
import 'package:maszynista_metra/models/exam_session_snapshot.dart';
import 'package:maszynista_metra/utils/exam_session_validation.dart';

ExamQuestion _q(String id, int options) => ExamQuestion(
      id: id,
      question: 'Pytanie $id',
      options: List.generate(options, (i) => 'odp $i'),
      correctIndex: 0,
      categories: const ['1'],
    );

ExamSessionSnapshot _session(List<ExamQuizItem> items, {int currentIndex = 0}) => ExamSessionSnapshot(
      sessionId: 's1',
      startedAt: DateTime(2026, 9, 28),
      config: const ExamSessionConfig(mode: ExamSessionMode.exam, questionCount: 40),
      items: items,
      currentIndex: currentIndex,
      answers: const [],
    );

void main() {
  final questions = [_q('q1', 4), _q('q2', 4), _q('q3', 3)];

  group('F082/F091: wznowienie sesji po odświeżeniu bazy pytań', () {
    test('wszystkie id istnieją i kolejności odpowiedzi pasują → można wznowić', () {
      final session = _session(const [
        ExamQuizItem(questionId: 'q1', shuffledOptionOrder: [3, 1, 0, 2]),
        ExamQuizItem(questionId: 'q3', shuffledOptionOrder: [2, 0, 1]),
      ], currentIndex: 1);
      expect(pausedSessionMatchesQuestions(session, questions), isTrue);
    });

    test('pytanie usunięte z materiału → sesja wygasa zamiast null-check w quizie', () {
      final session = _session(const [
        ExamQuizItem(questionId: 'q1', shuffledOptionOrder: [0, 1, 2, 3]),
        ExamQuizItem(questionId: 'q99', shuffledOptionOrder: [0, 1, 2, 3]),
      ]);
      expect(pausedSessionMatchesQuestions(session, questions), isFalse);
    });

    test('pytanie ma teraz inną liczbę odpowiedzi → sesja wygasa zamiast RangeError', () {
      final session = _session(const [
        ExamQuizItem(questionId: 'q3', shuffledOptionOrder: [0, 1, 2, 3]),
      ]);
      expect(pausedSessionMatchesQuestions(session, questions), isFalse);
    });

    test('indeks poza zakresem w zapisanej kolejności → sesja wygasa', () {
      final session = _session(const [
        ExamQuizItem(questionId: 'q3', shuffledOptionOrder: [0, 1, 5]),
      ]);
      expect(pausedSessionMatchesQuestions(session, questions), isFalse);
    });

    test('pusta sesja albo currentIndex poza listą → nie ma czego wznawiać', () {
      expect(pausedSessionMatchesQuestions(_session(const []), questions), isFalse);
      final session = _session(const [
        ExamQuizItem(questionId: 'q1', shuffledOptionOrder: [0, 1, 2, 3]),
      ], currentIndex: 1);
      expect(pausedSessionMatchesQuestions(session, questions), isFalse);
    });
  });
}
