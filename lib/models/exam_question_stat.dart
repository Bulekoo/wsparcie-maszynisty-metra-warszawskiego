/// Statystyka odpowiedzi na JEDNO pytanie egzaminu okresowego — napędza tryb
/// "Trudne pytania" (patrz exam_question_selector.dart/composeWeakest).
/// [difficult] przełącza się dopiero po 2 odpowiedziach z rzędu w tę samą
/// stronę (2 błędne → trudne, 2 poprawne → już nie trudne) — pojedyncza
/// odpowiedź nigdy sama nie zmienia flagi, więc naprzemienne
/// poprawna/błędna/poprawna/błędna nigdy jej nie ustawia.
class ExamQuestionStat {
  final int correctCount;
  final int wrongCount;
  final int correctStreak;
  final int wrongStreak;
  final bool difficult;

  const ExamQuestionStat({
    this.correctCount = 0,
    this.wrongCount = 0,
    this.correctStreak = 0,
    this.wrongStreak = 0,
    this.difficult = false,
  });

  ExamQuestionStat withResult(bool correct) {
    if (correct) {
      final streak = correctStreak + 1;
      return ExamQuestionStat(
        correctCount: correctCount + 1,
        wrongCount: wrongCount,
        correctStreak: streak,
        wrongStreak: 0,
        difficult: streak >= 2 ? false : difficult,
      );
    }
    final streak = wrongStreak + 1;
    return ExamQuestionStat(
      correctCount: correctCount,
      wrongCount: wrongCount + 1,
      correctStreak: 0,
      wrongStreak: streak,
      difficult: streak >= 2 ? true : difficult,
    );
  }

  Map<String, dynamic> toMap() => {
        'correctCount': correctCount,
        'wrongCount': wrongCount,
        'correctStreak': correctStreak,
        'wrongStreak': wrongStreak,
        'difficult': difficult,
      };

  factory ExamQuestionStat.fromMap(Map<String, dynamic> map) => ExamQuestionStat(
        correctCount: map['correctCount'] as int? ?? 0,
        wrongCount: map['wrongCount'] as int? ?? 0,
        correctStreak: map['correctStreak'] as int? ?? 0,
        wrongStreak: map['wrongStreak'] as int? ?? 0,
        difficult: map['difficult'] as bool? ?? false,
      );
}
