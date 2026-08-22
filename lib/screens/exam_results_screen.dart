import 'package:flutter/material.dart';

import '../models/exam_question.dart';
import '../models/exam_quiz_item.dart';
import '../models/exam_session_config.dart';
import '../models/exam_session_result.dart';
import '../models/exam_session_snapshot.dart';
import '../services/exam_progress_service.dart';
import '../utils/exam_question_selector.dart';
import 'exam_quiz_screen.dart';

/// Podsumowanie ukończonej sesji: wynik procentowy, zaliczenie/niezaliczenie
/// (z uwzględnieniem weta za błąd z Sygnalizacji — patrz ExamSessionResult),
/// lista błędów i szybkie akcje powtórki.
class ExamResultsScreen extends StatefulWidget {
  final ExamSessionResult result;
  final List<ExamQuestion> allQuestions;

  const ExamResultsScreen({super.key, required this.result, required this.allQuestions});

  @override
  State<ExamResultsScreen> createState() => _ExamResultsScreenState();
}

class _ExamResultsScreenState extends State<ExamResultsScreen> {
  final _progressService = ExamProgressService();
  bool _showMistakes = false;

  late final Map<String, ExamQuestion> _byId = {
    for (final q in widget.allQuestions) q.id: q,
  };

  List<ExamQuestion> get _missedQuestions => widget.result.answers
      .where((a) => !a.correct)
      .map((a) => _byId[a.questionId])
      .whereType<ExamQuestion>()
      .toList();

  Future<void> _startSession(ExamSessionConfig config, List<ExamQuestion> drawn) async {
    if (drawn.isEmpty) return;
    final items = drawn
        .map((q) => ExamQuizItem(
              questionId: q.id,
              shuffledOptionOrder: shuffleOptionOrder(q.options.length),
            ))
        .toList();
    final snapshot = ExamSessionSnapshot(
      sessionId: DateTime.now().microsecondsSinceEpoch.toString(),
      startedAt: DateTime.now(),
      config: config,
      items: items,
      currentIndex: 0,
      answers: const [],
    );
    await _progressService.savePausedSession(snapshot);
    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => ExamQuizScreen(allQuestions: widget.allQuestions, session: snapshot),
      ),
    );
  }

  Future<void> _retry() async {
    final config = widget.result.config;
    switch (config.mode) {
      case ExamSessionMode.exam:
        await _startSession(config, composeExamMode(widget.allQuestions));
      case ExamSessionMode.weakest:
        final starred = await _progressService.getStarredIds();
        final stats = await _progressService.getAllStats();
        final difficultById = {for (final e in stats.entries) e.key: e.value.difficult};
        await _startSession(
          config,
          composeWeakest(widget.allQuestions, starred, difficultById, cap: config.questionCount),
        );
      case ExamSessionMode.custom:
        final starred = config.starredOnly ? await _progressService.getStarredIds() : <String>{};
        final pool = poolForConfig(widget.allQuestions, config, starred);
        await _startSession(config, drawWithoutReplacement(pool, config.questionCount));
    }
  }

  Future<void> _reviewMistakesOnly() async {
    final missed = _missedQuestions;
    await _startSession(
      ExamSessionConfig(mode: ExamSessionMode.custom, questionCount: missed.length),
      missed,
    );
  }

  @override
  Widget build(BuildContext context) {
    final result = widget.result;
    final passed = result.passed;
    final color = passed ? Colors.green : Colors.red;

    return Scaffold(
      appBar: AppBar(title: const Text('Wynik')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Icon(passed ? Icons.emoji_events : Icons.sentiment_dissatisfied, size: 56, color: color),
          const SizedBox(height: 8),
          Center(
            child: Text(
              passed ? 'Zaliczone!' : 'Niezaliczone',
              style: Theme.of(context)
                  .textTheme
                  .headlineSmall
                  ?.copyWith(color: color, fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(height: 24),
          Center(
            child: SizedBox(
              width: 140,
              height: 140,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox(
                    width: 140,
                    height: 140,
                    child: CircularProgressIndicator(
                      value: result.percentage / 100,
                      strokeWidth: 10,
                      color: color,
                      backgroundColor: color.withValues(alpha: 0.15),
                    ),
                  ),
                  Text(
                    '${result.percentage}%',
                    style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: Text('${result.correctCount}/${result.total} poprawnych odpowiedzi'),
          ),
          if (result.sygnalizacjaVeto) ...[
            const SizedBox(height: 16),
            Card(
              color: Colors.red.shade50,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Row(
                  children: [
                    Icon(Icons.warning_amber, color: Colors.red),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Błędna odpowiedź z kategorii Sygnalizacja dyskwalifikuje wynik, '
                        'niezależnie od progu 75%.',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _retry,
            icon: const Icon(Icons.replay),
            label: const Text('Spróbuj ponownie'),
          ),
          if (_missedQuestions.isNotEmpty) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => setState(() => _showMistakes = !_showMistakes),
              icon: Icon(_showMistakes ? Icons.expand_less : Icons.expand_more),
              label: Text('Pokaż błędy (${_missedQuestions.length})'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _reviewMistakesOnly,
              icon: const Icon(Icons.fact_check),
              label: const Text('Powtórz tylko błędy'),
            ),
          ],
          if (_showMistakes) ...[
            const Divider(height: 32),
            for (final q in _missedQuestions) _buildMistakeTile(q),
          ],
        ],
      ),
    );
  }

  Widget _buildMistakeTile(ExamQuestion q) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(q.question, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.check, size: 16, color: Colors.green),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  q.options[q.correctIndex],
                  style: const TextStyle(color: Colors.green, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
