/// [chosenIndex] to indeks w ExamQuestion.options (już odszyfrowany z
/// pozycji wyświetlanej z powrotem na oryginalny indeks), nie pozycja na
/// ekranie.
class ExamAnsweredQuestion {
  final String questionId;
  final int chosenIndex;
  final bool correct;

  const ExamAnsweredQuestion({
    required this.questionId,
    required this.chosenIndex,
    required this.correct,
  });

  Map<String, dynamic> toMap() => {
        'questionId': questionId,
        'chosenIndex': chosenIndex,
        'correct': correct,
      };

  factory ExamAnsweredQuestion.fromMap(Map<String, dynamic> map) => ExamAnsweredQuestion(
        questionId: map['questionId'] as String,
        chosenIndex: map['chosenIndex'] as int,
        correct: map['correct'] as bool,
      );
}
