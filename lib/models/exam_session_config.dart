enum ExamSessionMode { custom, exam, weakest }

ExamSessionMode examSessionModeFromName(String name) => ExamSessionMode.values.firstWhere(
      (m) => m.name == name,
      orElse: () => ExamSessionMode.custom,
    );

/// Parametry sesji — wystarczające, żeby "Spróbuj ponownie" wylosowało nowy
/// zestaw pytań tym samym sposobem, bez powtarzania dokładnie tych samych
/// pytań. [categories]/[questionCount] mają znaczenie tylko dla [ExamSessionMode.custom]
/// — w trybach exam/weakest skład pytań jest w pełni wyznaczony przez samą
/// pulę (patrz exam_question_selector.dart).
class ExamSessionConfig {
  final ExamSessionMode mode;

  /// Puste = cała pula (bez kategorii bonusowej "81"). Ignorowane, gdy
  /// [starredOnly] jest ustawione, oraz w trybach exam/weakest.
  final List<String> categories;

  /// "Oznaczone gwiazdką" jako osobny wybór (nie kategoria) — pula to
  /// wtedy pytania z bieżącego zestawu gwiazdek w chwili losowania, nie
  /// zamrożona lista identyfikatorów, żeby "Spróbuj ponownie" uwzględniało
  /// gwiazdki dodane/odjęte w międzyczasie.
  final bool starredOnly;
  final int questionCount;

  const ExamSessionConfig({
    required this.mode,
    this.categories = const [],
    this.starredOnly = false,
    this.questionCount = 0,
  });

  Map<String, dynamic> toMap() => {
        'mode': mode.name,
        'categories': categories,
        'starredOnly': starredOnly,
        'questionCount': questionCount,
      };

  factory ExamSessionConfig.fromMap(Map<String, dynamic> map) => ExamSessionConfig(
        mode: examSessionModeFromName(map['mode'] as String? ?? 'custom'),
        categories: (map['categories'] as List?)?.cast<String>() ?? const [],
        starredOnly: map['starredOnly'] as bool? ?? false,
        questionCount: map['questionCount'] as int? ?? 0,
      );
}
