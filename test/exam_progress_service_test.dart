import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:maszynista_metra/models/exam_answered_question.dart';
import 'package:maszynista_metra/models/exam_session_config.dart';
import 'package:maszynista_metra/models/exam_session_history_entry.dart';
import 'package:maszynista_metra/models/exam_session_result.dart';
import 'package:maszynista_metra/models/exam_session_snapshot.dart';
import 'package:maszynista_metra/services/exam_progress_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('gwiazdki', () {
    test('toggleStarred dodaje i usuwa', () async {
      final service = ExamProgressService();
      var ids = await service.toggleStarred('q1');
      expect(ids, {'q1'});
      ids = await service.toggleStarred('q2');
      expect(ids, {'q1', 'q2'});
      ids = await service.toggleStarred('q1');
      expect(ids, {'q2'});
      expect(await service.getStarredIds(), {'q2'});
    });
  });

  group('statystyki pytań', () {
    test('recordAnswer aktualizuje streaki i difficult przez SharedPreferences', () async {
      final service = ExamProgressService();
      await service.recordAnswer('q1', false);
      await service.recordAnswer('q1', false);
      final stat = await service.getStat('q1');
      expect(stat.difficult, isTrue);
      expect(stat.wrongCount, 2);
    });

    test('nietknięte pytanie ma domyślny stan', () async {
      final service = ExamProgressService();
      final stat = await service.getStat('nieznane');
      expect(stat.correctCount, 0);
      expect(stat.difficult, isFalse);
    });
  });

  group('historia sesji', () {
    test('dodaje najnowsze na początek i przycina do 15', () async {
      final service = ExamProgressService();
      for (var i = 0; i < 20; i++) {
        final result = ExamSessionResult.compute(
          sessionId: 's$i',
          config: const ExamSessionConfig(mode: ExamSessionMode.custom),
          answers: const [ExamAnsweredQuestion(questionId: 'q', chosenIndex: 0, correct: true)],
          categoriesForQuestion: (_) => const [],
        );
        await service.appendHistory(ExamSessionHistoryEntry.fromResult(result));
      }
      final history = await service.getHistory();
      expect(history, hasLength(15));
      expect(history.first.sessionId, 's19', reason: 'najnowsza sesja powinna być pierwsza');
      expect(history.last.sessionId, 's5');
    });
  });

  group('sesja w trakcie', () {
    test('save/get/clear round-trip', () async {
      final service = ExamProgressService();
      expect(await service.getPausedSession(), isNull);

      final snapshot = ExamSessionSnapshot(
        sessionId: 'abc',
        startedAt: DateTime(2026, 1, 1),
        config: const ExamSessionConfig(mode: ExamSessionMode.exam, questionCount: 40),
        items: const [],
        currentIndex: 3,
        answers: const [],
      );
      await service.savePausedSession(snapshot);
      final restored = await service.getPausedSession();
      expect(restored, isNotNull);
      expect(restored!.sessionId, 'abc');
      expect(restored.currentIndex, 3);
      expect(restored.config.mode, ExamSessionMode.exam);

      await service.clearPausedSession();
      expect(await service.getPausedSession(), isNull);
    });
  });
}
