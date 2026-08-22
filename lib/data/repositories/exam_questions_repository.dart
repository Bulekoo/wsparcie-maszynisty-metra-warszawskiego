import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../../models/exam_question.dart';

/// Baza pytań egzaminu okresowego wczytywana z assets/exam_questions/questions.json
/// — dane statyczne (identyczne dla każdego użytkownika, nie zmieniają się w
/// czasie działania appki), więc trzymane w pamięci po pierwszym wczytaniu,
/// tak jak FleetRepository.
class ExamQuestionsRepository {
  static List<ExamQuestion>? _questions;

  /// Kategoria wykluczona z puli "Wszystkie" i z trybów egzamin/trudne
  /// pytania — dostępna tylko jako osobno wybieralny kafelek w praktyce
  /// niestandardowej (patrz reference-app "seria 81").
  static const bonusCategory = '81';

  /// Błędna odpowiedź z tej kategorii dyskwalifikuje sesję niezależnie od
  /// wyniku procentowego — patrz ExamSessionResult.compute.
  static const signalingCategory = 'sygnalizacja';

  static const Map<String, String> categoryLabels = {
    'skoda': 'Škoda / Varsovia',
    'inspiro': 'Inspiro',
    'sygnalizacja': 'Sygnalizacja',
    'instrukcja': 'Instrukcja',
    'metropolis': 'Metropolis',
    'sop': 'SOP',
    'linia2': 'Linia M2',
    '81': 'Bonus (seria 81)',
  };

  Future<List<ExamQuestion>> getAll() async {
    await _ensureLoaded();
    return _questions!;
  }

  /// Liczba pytań per kategoria — do wyświetlenia na kafelkach wyboru
  /// zakresu. Pytania z kategorii [bonusCategory] NIE wliczają się do żadnej
  /// innej kategorii tutaj (nie nachodzą się w danych źródłowych).
  Future<Map<String, int>> categoryCounts() async {
    await _ensureLoaded();
    final counts = <String, int>{};
    for (final q in _questions!) {
      for (final cat in q.categories) {
        counts[cat] = (counts[cat] ?? 0) + 1;
      }
    }
    return counts;
  }

  static Future<void> _ensureLoaded() async {
    if (_questions != null) return;
    final raw = await rootBundle.loadString('assets/exam_questions/questions.json');
    final data = json.decode(raw) as Map<String, dynamic>;
    _questions = (data['questions'] as List)
        .map((q) => ExamQuestion.fromMap(q as Map<String, dynamic>))
        .toList();
  }
}
