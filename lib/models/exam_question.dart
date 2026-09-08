class ExamQuestion {
  final String id;
  final String question;
  final List<String> options;
  final int correctIndex;
  final String? imagePath;
  final List<String> categories;

  ExamQuestion({
    required this.id,
    required this.question,
    required this.options,
    required this.correctIndex,
    this.imagePath,
    required this.categories,
  });

  /// Nazwa pliku grafiki w zestawie pobranym z funkcji chmurowej (patrz
  /// ExamQuestionsRepository.imageBytes) — [imagePath] w JSON-ie jest już
  /// znormalizowany (bez wiodącego `./` czy `images/`), ale odcinamy je
  /// defensywnie na wypadek przyszłej ręcznej edycji pliku.
  String? get imageName {
    final path = imagePath;
    if (path == null) return null;
    var normalized = path;
    if (normalized.startsWith('./')) normalized = normalized.substring(2);
    if (normalized.startsWith('images/')) {
      normalized = normalized.substring('images/'.length);
    }
    return normalized;
  }

  factory ExamQuestion.fromMap(Map<String, dynamic> map) => ExamQuestion(
        id: map['id'] as String,
        question: map['question'] as String,
        options: (map['content'] as List).cast<String>(),
        correctIndex: map['correct'] as int,
        imagePath: map['image'] as String?,
        categories: (map['category'] as List).cast<String>(),
      );
}
