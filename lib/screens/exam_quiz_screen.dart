import 'package:flutter/material.dart';

import '../data/repositories/exam_questions_repository.dart';
import '../models/exam_answered_question.dart';
import '../models/exam_question.dart';
import '../models/exam_session_history_entry.dart';
import '../models/exam_session_result.dart';
import '../models/exam_session_snapshot.dart';
import '../services/exam_progress_service.dart';
import 'exam_results_screen.dart';

/// Ekran zadawania pytań — jedno pytanie na raz, natychmiastowa informacja
/// zwrotna po odpowiedzi. [session] może być świeżo utworzoną sesją
/// (currentIndex 0) albo wznowioną z ExamProgressService.
class ExamQuizScreen extends StatefulWidget {
  final List<ExamQuestion> allQuestions;
  final ExamSessionSnapshot session;

  const ExamQuizScreen({super.key, required this.allQuestions, required this.session});

  @override
  State<ExamQuizScreen> createState() => _ExamQuizScreenState();
}

class _ExamQuizScreenState extends State<ExamQuizScreen> {
  final _progressService = ExamProgressService();
  late final Map<String, ExamQuestion> _byId;
  late int _currentIndex;
  late List<ExamAnsweredQuestion> _answers;
  Set<String> _starredIds = {};

  bool _showFeedback = false;
  int? _chosenOriginalIndex;
  bool _lastCorrect = false;

  @override
  void initState() {
    super.initState();
    _byId = {for (final q in widget.allQuestions) q.id: q};
    _currentIndex = widget.session.currentIndex;
    _answers = List.from(widget.session.answers);
    _progressService.getStarredIds().then((ids) {
      if (mounted) setState(() => _starredIds = ids);
    });
  }

  ExamQuestion get _currentQuestion => _byId[widget.session.items[_currentIndex].questionId]!;

  Future<void> _onAnswer(int originalIndex) async {
    if (_showFeedback) return;
    final question = _currentQuestion;
    final correct = originalIndex == question.correctIndex;
    setState(() {
      _showFeedback = true;
      _chosenOriginalIndex = originalIndex;
      _lastCorrect = correct;
    });
    await _progressService.recordAnswer(question.id, correct);
  }

  Future<void> _onNext() async {
    final question = _currentQuestion;
    final answers = [
      ..._answers,
      ExamAnsweredQuestion(
        questionId: question.id,
        chosenIndex: _chosenOriginalIndex!,
        correct: _lastCorrect,
      ),
    ];
    final nextIndex = _currentIndex + 1;

    if (nextIndex >= widget.session.items.length) {
      await _finish(answers);
      return;
    }

    final updatedSnapshot = widget.session.copyWith(currentIndex: nextIndex, answers: answers);
    await _progressService.savePausedSession(updatedSnapshot);
    setState(() {
      _answers = answers;
      _currentIndex = nextIndex;
      _showFeedback = false;
      _chosenOriginalIndex = null;
    });
  }

  Future<void> _finish(List<ExamAnsweredQuestion> answers) async {
    final result = ExamSessionResult.compute(
      sessionId: widget.session.sessionId,
      config: widget.session.config,
      answers: answers,
      categoriesForQuestion: (id) => _byId[id]?.categories ?? const [],
    );
    await _progressService.appendHistory(ExamSessionHistoryEntry.fromResult(result));
    await _progressService.clearPausedSession();
    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => ExamResultsScreen(result: result, allQuestions: widget.allQuestions),
      ),
    );
  }

  Future<void> _toggleStar() async {
    final ids = await _progressService.toggleStarred(_currentQuestion.id);
    if (mounted) setState(() => _starredIds = ids);
  }

  @override
  Widget build(BuildContext context) {
    final question = _currentQuestion;
    final item = widget.session.items[_currentIndex];
    final total = widget.session.items.length;
    final isLast = _currentIndex == total - 1;
    final correctCount = _answers.where((a) => a.correct).length;
    final wrongCount = _answers.length - correctCount;
    final isStarred = _starredIds.contains(question.id);

    return Scaffold(
      appBar: AppBar(
        title: Text('Pytanie ${_currentIndex + 1}/$total'),
        actions: [
          IconButton(
            icon: Icon(isStarred ? Icons.star : Icons.star_border),
            color: isStarred ? Colors.amber : null,
            onPressed: _toggleStar,
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(4),
          child: LinearProgressIndicator(value: (_currentIndex) / total),
        ),
      ),
      body: Stack(
        children: [
          SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  children: [
                    Icon(Icons.check_circle, size: 18, color: Colors.green.shade600),
                    const SizedBox(width: 4),
                    Text('$correctCount'),
                    const SizedBox(width: 16),
                    Icon(Icons.cancel, size: 18, color: Colors.red.shade600),
                    const SizedBox(width: 4),
                    Text('$wrongCount'),
                  ],
                ),
                const SizedBox(height: 12),
                Text(question.question, style: Theme.of(context).textTheme.titleLarge),
                if (question.imageName != null) ...[
                  const SizedBox(height: 12),
                  Center(child: _questionImage(question.imageName!)),
                ],
                const SizedBox(height: 20),
                for (final originalIndex in item.shuffledOptionOrder)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: OutlinedButton(
                      onPressed: _showFeedback ? null : () => _onAnswer(originalIndex),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.all(16),
                        alignment: Alignment.centerLeft,
                      ),
                      child: Text(question.options[originalIndex]),
                    ),
                  ),
              ],
            ),
          ),
          if (_showFeedback) _buildFeedbackOverlay(question, isLast),
        ],
      ),
    );
  }

  Widget _buildFeedbackOverlay(ExamQuestion question, bool isLast) {
    final color = _lastCorrect ? Colors.green : Colors.red;
    return Positioned.fill(
      child: Container(
        color: color.withValues(alpha: 0.92),
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _lastCorrect ? Icons.check_circle : Icons.cancel,
                color: Colors.white,
                size: 56,
              ),
              const SizedBox(height: 12),
              Text(
                _lastCorrect ? 'Poprawnie!' : 'Błędna odpowiedź',
                style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold),
              ),
              if (!_lastCorrect) ...[
                const SizedBox(height: 8),
                Text(
                  'Prawidłowa odpowiedź:',
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.85)),
                ),
                const SizedBox(height: 4),
                Text(
                  question.options[question.correctIndex],
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 16),
                ),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _onNext,
                style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: color),
                child: Text(isLast ? 'Zakończ' : 'Dalej →'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Grafiki przychodzą razem z pytaniami z funkcji chmurowej (patrz
  /// ExamMaterialService), a nie z assetów — stąd Image.memory zamiast
  /// Image.asset. Ten sam komunikat zastępczy co wcześniej, gdy grafiki
  /// zabrakło w pobranym zestawie.
  Widget _questionImage(String name) {
    final bytes = ExamQuestionsRepository.imageBytes(name);
    if (bytes == null) return _missingImageNotice();
    return Image.memory(
      bytes,
      height: 180,
      errorBuilder: (context, error, stack) => _missingImageNotice(),
    );
  }

  Widget _missingImageNotice() => const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Text(
          '[Brak grafiki]',
          style: TextStyle(fontStyle: FontStyle.italic, color: Colors.grey),
        ),
      );
}
