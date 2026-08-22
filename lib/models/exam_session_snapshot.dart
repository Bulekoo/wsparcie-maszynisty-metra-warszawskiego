import 'exam_answered_question.dart';
import 'exam_quiz_item.dart';
import 'exam_session_config.dart';

/// Stan sesji w trakcie — zapisywany po KAŻDEJ odpowiedzi (patrz
/// ExamProgressService.savePausedSession), żeby wyjście z ekranu w dowolnym
/// momencie było wznawialne, tak samo jak reference-app-owy "paused session".
class ExamSessionSnapshot {
  final String sessionId;
  final DateTime startedAt;
  final ExamSessionConfig config;
  final List<ExamQuizItem> items;
  final int currentIndex;
  final List<ExamAnsweredQuestion> answers;

  const ExamSessionSnapshot({
    required this.sessionId,
    required this.startedAt,
    required this.config,
    required this.items,
    required this.currentIndex,
    required this.answers,
  });

  ExamSessionSnapshot copyWith({
    int? currentIndex,
    List<ExamAnsweredQuestion>? answers,
  }) => ExamSessionSnapshot(
        sessionId: sessionId,
        startedAt: startedAt,
        config: config,
        items: items,
        currentIndex: currentIndex ?? this.currentIndex,
        answers: answers ?? this.answers,
      );

  Map<String, dynamic> toMap() => {
        'sessionId': sessionId,
        'startedAt': startedAt.toIso8601String(),
        'config': config.toMap(),
        'items': items.map((i) => i.toMap()).toList(),
        'currentIndex': currentIndex,
        'answers': answers.map((a) => a.toMap()).toList(),
      };

  factory ExamSessionSnapshot.fromMap(Map<String, dynamic> map) => ExamSessionSnapshot(
        sessionId: map['sessionId'] as String,
        startedAt: DateTime.parse(map['startedAt'] as String),
        config: ExamSessionConfig.fromMap(map['config'] as Map<String, dynamic>),
        items: (map['items'] as List)
            .map((i) => ExamQuizItem.fromMap(i as Map<String, dynamic>))
            .toList(),
        currentIndex: map['currentIndex'] as int,
        answers: (map['answers'] as List)
            .map((a) => ExamAnsweredQuestion.fromMap(a as Map<String, dynamic>))
            .toList(),
      );
}
