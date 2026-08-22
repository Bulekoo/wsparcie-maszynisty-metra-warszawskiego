import 'exam_session_config.dart';
import 'exam_session_result.dart';

/// Wersja wyniku sesji do trwałego zapisu w historii (ostatnie 15, patrz
/// ExamProgressService) — celowo bez pełnej listy odpowiedzi, żeby log nie
/// rósł bez ograniczeń.
class ExamSessionHistoryEntry {
  final String sessionId;
  final ExamSessionMode mode;
  final DateTime finishedAt;
  final int total;
  final int correctCount;
  final bool passed;
  final bool sygnalizacjaVeto;

  const ExamSessionHistoryEntry({
    required this.sessionId,
    required this.mode,
    required this.finishedAt,
    required this.total,
    required this.correctCount,
    required this.passed,
    required this.sygnalizacjaVeto,
  });

  factory ExamSessionHistoryEntry.fromResult(ExamSessionResult result) => ExamSessionHistoryEntry(
        sessionId: result.sessionId,
        mode: result.config.mode,
        finishedAt: result.finishedAt,
        total: result.total,
        correctCount: result.correctCount,
        passed: result.passed,
        sygnalizacjaVeto: result.sygnalizacjaVeto,
      );

  Map<String, dynamic> toMap() => {
        'sessionId': sessionId,
        'mode': mode.name,
        'finishedAt': finishedAt.toIso8601String(),
        'total': total,
        'correctCount': correctCount,
        'passed': passed,
        'sygnalizacjaVeto': sygnalizacjaVeto,
      };

  factory ExamSessionHistoryEntry.fromMap(Map<String, dynamic> map) => ExamSessionHistoryEntry(
        sessionId: map['sessionId'] as String,
        mode: examSessionModeFromName(map['mode'] as String? ?? 'custom'),
        finishedAt: DateTime.parse(map['finishedAt'] as String),
        total: map['total'] as int,
        correctCount: map['correctCount'] as int,
        passed: map['passed'] as bool,
        sygnalizacjaVeto: map['sygnalizacjaVeto'] as bool? ?? false,
      );
}
