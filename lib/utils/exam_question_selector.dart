import 'dart:math';

import '../data/repositories/exam_questions_repository.dart';
import '../models/exam_question.dart';
import '../models/exam_session_config.dart';

/// Losuje [count] pytań z [pool] bez powtórzeń. Przycina do rozmiaru puli
/// zamiast rzucać wyjątkiem, gdy pula jest mniejsza niż [count] — wywołujące
/// ekrany same pilnują, żeby to nie zaskoczyło użytkownika (np. przycisk
/// trybu "Trudne pytania" jest wyszarzony, gdy pula kandydatów jest pusta).
List<ExamQuestion> drawWithoutReplacement(
  List<ExamQuestion> pool,
  int count, {
  Random? random,
}) {
  final shuffled = List<ExamQuestion>.from(pool)..shuffle(random ?? Random());
  final take = count.clamp(0, shuffled.length);
  return shuffled.sublist(0, take);
}

/// Kolejność wyświetlania odpowiedzi (indeksy do ExamQuestion.options) —
/// losowana raz przy tworzeniu pytania w sesji, nie przy każdym renderze.
List<int> shuffleOptionOrder(int optionCount, {Random? random}) =>
    List<int>.generate(optionCount, (i) => i)..shuffle(random ?? Random());

/// Tryb egzaminu: dokładnie 40 pytań = 10 z kategorii "sygnalizacja" + 30 z
/// pozostałych (bez sygnalizacji i bez kategorii bonusowej "81") — ta sama
/// kompozycja co w referencyjnej aplikacji koleżeńskiej. "Pozostałe" to
/// ścisły dopełniacz sygnalizacji (pytanie należące jednocześnie do
/// sygnalizacji i innej kategorii nadal liczy się jako sygnalizacja, nie
/// trafia do puli 30), żeby zasada "jeden błąd z sygnalizacji = egzamin
/// niezaliczony" była jednoznaczna niezależnie od wielo-kategoryjności pytań.
/// Wynik jest dodatkowo przetasowany, żeby pytania z sygnalizacji nie
/// zawsze wypadały jako pierwsze 10.
List<ExamQuestion> composeExamMode(List<ExamQuestion> all, {Random? random}) {
  final rnd = random ?? Random();
  final signaling = all
      .where((q) => q.categories.contains(ExamQuestionsRepository.signalingCategory))
      .toList();
  final others = all
      .where((q) =>
          !q.categories.contains(ExamQuestionsRepository.signalingCategory) &&
          !q.categories.contains(ExamQuestionsRepository.bonusCategory))
      .toList();
  final combined = <ExamQuestion>[
    ...drawWithoutReplacement(signaling, 10, random: rnd),
    ...drawWithoutReplacement(others, 30, random: rnd),
  ]..shuffle(rnd);
  return combined;
}

/// Pula pytań odpowiadająca [ExamSessionConfig] trybu custom — wspólna dla
/// ekranu ustawień (pierwsze losowanie) i ekranu wyników ("Spróbuj
/// ponownie"), żeby obie strony liczyły pulę dokładnie tak samo.
List<ExamQuestion> poolForConfig(
  List<ExamQuestion> all,
  ExamSessionConfig config,
  Set<String> starredIds,
) {
  if (config.starredOnly) {
    return all.where((q) => starredIds.contains(q.id)).toList();
  }
  if (config.categories.isEmpty) {
    return all.where((q) => !q.categories.contains(ExamQuestionsRepository.bonusCategory)).toList();
  }
  return all.where((q) => q.categories.any(config.categories.contains)).toList();
}

/// Tryb "Trudne pytania": suma pytań oznaczonych gwiazdką i pytań
/// oznaczonych jako [ExamQuestionStat.difficult] (2 błędy z rzędu), bez
/// duplikatów, przycięta do [cap].
List<ExamQuestion> composeWeakest(
  List<ExamQuestion> all,
  Set<String> starredIds,
  Map<String, bool> difficultById, {
  int cap = 30,
  Random? random,
}) {
  final candidates = all
      .where((q) => starredIds.contains(q.id) || (difficultById[q.id] ?? false))
      .toList();
  return drawWithoutReplacement(candidates, cap, random: random);
}
