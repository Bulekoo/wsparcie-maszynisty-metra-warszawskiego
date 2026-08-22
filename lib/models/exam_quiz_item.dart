/// Jedno pytanie w konkretnej sesji, z kolejnością odpowiedzi wylosowaną RAZ
/// przy tworzeniu sesji — [shuffledOptionOrder][pozycjaWyświetlana] to indeks
/// w ExamQuestion.options. Zapisujemy tę kolejność (nie losujemy jej na nowo
/// przy każdym renderze), żeby wznowiona sesja pokazywała odpowiedzi w tej
/// samej kolejności co przed przerwaniem.
class ExamQuizItem {
  final String questionId;
  final List<int> shuffledOptionOrder;

  const ExamQuizItem({required this.questionId, required this.shuffledOptionOrder});

  Map<String, dynamic> toMap() => {
        'questionId': questionId,
        'shuffledOptionOrder': shuffledOptionOrder,
      };

  factory ExamQuizItem.fromMap(Map<String, dynamic> map) => ExamQuizItem(
        questionId: map['questionId'] as String,
        shuffledOptionOrder: (map['shuffledOptionOrder'] as List).cast<int>(),
      );
}
