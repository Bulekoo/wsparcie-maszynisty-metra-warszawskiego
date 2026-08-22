import 'exam_answered_question.dart';
import 'exam_session_config.dart';

/// Podsumowanie ukończonej sesji — tylko w pamięci (nie zapisywane wprost;
/// patrz ExamSessionHistoryEntry.fromResult dla wersji trwałej).
class ExamSessionResult {
  final String sessionId;
  final ExamSessionConfig config;
  final int total;
  final int correctCount;
  final int percentage;

  /// Czy padła błędna odpowiedź na pytanie z kategorii "sygnalizacja" —
  /// dyskwalifikuje wynik NIEZALEŻNIE od trybu sesji i mimo progu 75%, tak
  /// samo jak w referencyjnej aplikacji koleżeńskiej (App.jsx: hasSygnalizacjaError
  /// ustawiane bezwarunkowo, nie tylko w trybie egzaminu) — pojedynczy błąd z
  /// sygnalizacji w praktyce dyskwalifikuje na prawdziwym egzaminie.
  final bool sygnalizacjaVeto;
  final bool passed;
  final List<ExamAnsweredQuestion> answers;
  final DateTime finishedAt;

  const ExamSessionResult({
    required this.sessionId,
    required this.config,
    required this.total,
    required this.correctCount,
    required this.percentage,
    required this.sygnalizacjaVeto,
    required this.passed,
    required this.answers,
    required this.finishedAt,
  });

  static const int passThreshold = 75;

  factory ExamSessionResult.compute({
    required String sessionId,
    required ExamSessionConfig config,
    required List<ExamAnsweredQuestion> answers,
    required List<String> Function(String questionId) categoriesForQuestion,
    DateTime? finishedAt,
  }) {
    final total = answers.length;
    final correctCount = answers.where((a) => a.correct).length;
    final percentage = total == 0 ? 0 : ((correctCount / total) * 100).round();
    final sygnalizacjaVeto = answers.any(
      (a) => !a.correct && categoriesForQuestion(a.questionId).contains('sygnalizacja'),
    );
    return ExamSessionResult(
      sessionId: sessionId,
      config: config,
      total: total,
      correctCount: correctCount,
      percentage: percentage,
      sygnalizacjaVeto: sygnalizacjaVeto,
      passed: percentage >= passThreshold && !sygnalizacjaVeto,
      answers: answers,
      finishedAt: finishedAt ?? DateTime.now(),
    );
  }
}
