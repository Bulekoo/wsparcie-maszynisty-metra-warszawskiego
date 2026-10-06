import 'package:flutter/material.dart';

import '../data/repositories/exam_questions_repository.dart';
import '../models/exam_question.dart';
import '../models/exam_question_stat.dart';
import '../models/exam_quiz_item.dart';
import '../models/exam_session_config.dart';
import '../models/exam_session_snapshot.dart';
import '../services/exam_progress_service.dart';
import '../utils/exam_question_selector.dart';
import '../utils/exam_session_validation.dart';
import 'exam_quiz_screen.dart';

/// Ekran startowy nauki do egzaminu okresowego — wybór zakresu pytań i
/// trybu (własny/egzamin/trudne pytania), plus wznowienie przerwanej sesji.
class ExamSetupScreen extends StatefulWidget {
  const ExamSetupScreen({super.key});

  @override
  State<ExamSetupScreen> createState() => _ExamSetupScreenState();
}

class _ExamSetupScreenState extends State<ExamSetupScreen> {
  final _repository = ExamQuestionsRepository();
  final _progressService = ExamProgressService();

  bool _loading = true;
  String? _loadError;
  List<ExamQuestion> _allQuestions = [];
  Map<String, int> _categoryCounts = {};
  Set<String> _starredIds = {};
  Map<String, ExamQuestionStat> _stats = {};
  ExamSessionSnapshot? _pausedSession;

  /// 'all', 'starred' albo klucze prawdziwych kategorii (w tym '81') —
  /// 'all'/'starred' są wzajemnie wykluczające się z resztą, patrz [_toggleSelection].
  Set<String> _selection = {'all'};
  int _questionCount = 30;
  bool _manualCount = false;
  final _countController = TextEditingController(text: '30');

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _countController.dispose();
    super.dispose();
  }

  Widget _buildLoadError() => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, size: 48, color: Colors.grey),
              const SizedBox(height: 16),
              Text(_loadError!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh),
                label: const Text('Spróbuj ponownie'),
              ),
            ],
          ),
        ),
      );

  Future<void> _load() async {
    if (!_loading) setState(() => _loading = true);
    try {
      final questions = await _repository.getAll();
      final counts = await _repository.categoryCounts();
      final starred = await _progressService.getStarredIds();
      final stats = await _progressService.getAllStats();
      var paused = await _progressService.getPausedSession();
      // Migawka z poprzedniego zestawu pytań (materiał odświeżony po 7
      // dniach, pytanie usunięte/przenumerowane) wysypywała ekran quizu przy
      // "Wznów" — patrz pausedSessionMatchesQuestions. Lepiej uczciwie ją
      // wygasić i powiedzieć dlaczego, niż zostawić baner, który nie działa.
      var pausedExpired = false;
      if (paused != null && !pausedSessionMatchesQuestions(paused, questions)) {
        await _progressService.clearPausedSession();
        paused = null;
        pausedExpired = true;
      }
      if (!mounted) return;
      if (pausedExpired) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Zestaw pytań został zaktualizowany — przerwana sesja wygasła'),
          ),
        );
      }
      setState(() {
        _allQuestions = questions;
        _categoryCounts = counts;
        _starredIds = starred;
        _stats = stats;
        _pausedSession = paused;
        _loading = false;
        _loadError = null;
        _recomputeDefaultCount();
      });
    } catch (_) {
      // Materiał egzaminu przychodzi teraz z sieci (patrz
      // ExamMaterialService), a nie z assetu, więc pierwsze pobranie bez
      // zasięgu potrafi się nie udać — bez tego ekran zostawał na zawsze na
      // kręciołku, bez żadnego wyjaśnienia.
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = 'Nie udało się pobrać pytań. Sprawdź połączenie — '
            'materiał zapisze się na urządzeniu i kolejnym razem zadziała też offline.';
      });
    }
  }

  int get _poolCount => _selection.contains('starred')
      ? _starredIds.length
      : _selection.contains('all')
          ? _allQuestions
              .where((q) => !q.categories.contains(ExamQuestionsRepository.bonusCategory))
              .length
          : _allQuestions.where((q) => q.categories.any(_selection.contains)).length;

  int get _difficultPoolCount {
    final ids = <String>{
      ..._starredIds,
      for (final entry in _stats.entries)
        if (entry.value.difficult) entry.key,
    };
    return _allQuestions.where((q) => ids.contains(q.id)).length;
  }

  void _recomputeDefaultCount() {
    if (_manualCount) return;
    _questionCount = _poolCount.clamp(0, 30);
    _countController.text = _questionCount.toString();
  }

  void _toggleSelection(String key) {
    setState(() {
      if (key == 'all' || key == 'starred') {
        _selection = {key};
      } else {
        _selection.remove('all');
        _selection.remove('starred');
        if (!_selection.add(key)) {
          _selection.remove(key);
          if (_selection.isEmpty) _selection = {'all'};
        }
      }
      _recomputeDefaultCount();
    });
  }

  ExamSessionConfig get _currentConfig => ExamSessionConfig(
        mode: ExamSessionMode.custom,
        categories: _selection.contains('all') || _selection.contains('starred')
            ? const []
            : _selection.toList(),
        starredOnly: _selection.contains('starred'),
        questionCount: _questionCount,
      );

  Future<void> _startCustom() async {
    final starredIds = _selection.contains('starred') ? _starredIds : <String>{};
    final pool = poolForConfig(_allQuestions, _currentConfig, starredIds);
    if (pool.isEmpty || _questionCount <= 0) return;
    await _startSession(_currentConfig, drawWithoutReplacement(pool, _questionCount));
  }

  Future<void> _startExam() async {
    final drawn = composeExamMode(_allQuestions);
    await _startSession(
      const ExamSessionConfig(mode: ExamSessionMode.exam, questionCount: 40),
      drawn,
    );
  }

  Future<void> _startWeakest() async {
    final difficultById = {
      for (final entry in _stats.entries) entry.key: entry.value.difficult,
    };
    final drawn = composeWeakest(_allQuestions, _starredIds, difficultById);
    if (drawn.isEmpty) return;
    await _startSession(
      ExamSessionConfig(mode: ExamSessionMode.weakest, questionCount: drawn.length),
      drawn,
    );
  }

  Future<void> _startSession(ExamSessionConfig config, List<ExamQuestion> drawn) async {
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
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ExamQuizScreen(allQuestions: _allQuestions, session: snapshot),
      ),
    );
    if (mounted) _load();
  }

  Future<void> _resumeSession() async {
    final session = _pausedSession;
    if (session == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ExamQuizScreen(allQuestions: _allQuestions, session: session),
      ),
    );
    if (mounted) _load();
  }

  Future<void> _discardPausedSession() async {
    await _progressService.clearPausedSession();
    if (!mounted) return;
    setState(() => _pausedSession = null);
  }

  void _showHistory() async {
    final history = await _progressService.getHistory();
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: history.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Brak zapisanych sesji.'),
              )
            : ListView.builder(
                shrinkWrap: true,
                itemCount: history.length,
                itemBuilder: (context, i) {
                  final e = history[i];
                  return ListTile(
                    leading: Icon(
                      e.passed ? Icons.check_circle : Icons.cancel,
                      color: e.passed ? Colors.green : Colors.red,
                    ),
                    title: Text('${e.correctCount}/${e.total} · ${_modeLabel(e.mode)}'),
                    subtitle: Text(_formatDate(e.finishedAt)),
                    trailing: e.sygnalizacjaVeto
                        ? const Tooltip(
                            message: 'Błąd z kategorii Sygnalizacja',
                            child: Icon(Icons.warning_amber, color: Colors.orange),
                          )
                        : null,
                  );
                },
              ),
      ),
    );
  }

  String _modeLabel(ExamSessionMode mode) => switch (mode) {
        ExamSessionMode.exam => 'Egzamin',
        ExamSessionMode.weakest => 'Trudne pytania',
        ExamSessionMode.custom => 'Własny zestaw',
      };

  String _formatDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year} '
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Egzamin okresowy'),
        actions: [
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: 'Historia sesji',
            onPressed: _loading ? null : _showHistory,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
          ? _buildLoadError()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_pausedSession != null) _buildResumeBanner(),
                Text('Wybór zakresu pytań', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                _buildCategoryChips(),
                const SizedBox(height: 20),
                TextField(
                  controller: _countController,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Liczba pytań z puli',
                    helperText: 'Dostępnych: $_poolCount',
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (value) {
                    final parsed = int.tryParse(value);
                    if (parsed == null) return;
                    _manualCount = true;
                    _questionCount = parsed.clamp(0, _poolCount);
                  },
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _poolCount == 0 || _questionCount <= 0 ? null : _startCustom,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Rozpocznij naukę'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _startExam,
                  icon: const Icon(Icons.school),
                  label: const Text('Tryb egzaminu — 40 pytań (10 z Sygnalizacji)'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _difficultPoolCount == 0 ? null : _startWeakest,
                  icon: const Icon(Icons.refresh),
                  label: Text(
                    _difficultPoolCount == 0
                        ? 'Trudne pytania — brak danych'
                        : 'Trudne pytania ($_difficultPoolCount)',
                  ),
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    'Pytanie trafia tu po 2 błędach z rzędu. Znika po 2 poprawnych z rzędu.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildResumeBanner() {
    final session = _pausedSession!;
    return Card(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            const Icon(Icons.play_circle_outline),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Wznów test — pytanie ${session.currentIndex + 1}/${session.items.length}',
              ),
            ),
            TextButton(onPressed: _resumeSession, child: const Text('Wznów')),
            TextButton(onPressed: _discardPausedSession, child: const Text('Odrzuć')),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryChips() {
    final chips = <Widget>[
      _chip('all', 'Wszystkie', _allQuestions
          .where((q) => !q.categories.contains(ExamQuestionsRepository.bonusCategory))
          .length),
      _chip('starred', 'Oznaczone ⭐', _starredIds.length),
      for (final entry in ExamQuestionsRepository.categoryLabels.entries)
        if (entry.key != ExamQuestionsRepository.bonusCategory)
          _chip(entry.key, entry.value, _categoryCounts[entry.key] ?? 0),
      _chip(
        ExamQuestionsRepository.bonusCategory,
        ExamQuestionsRepository.categoryLabels[ExamQuestionsRepository.bonusCategory]!,
        _categoryCounts[ExamQuestionsRepository.bonusCategory] ?? 0,
      ),
    ];
    return Wrap(spacing: 8, runSpacing: 8, children: chips);
  }

  Widget _chip(String key, String label, int count) {
    final selected = _selection.contains(key);
    return FilterChip(
      label: Text('$label ($count)'),
      selected: selected,
      onSelected: (_) => _toggleSelection(key),
    );
  }
}
