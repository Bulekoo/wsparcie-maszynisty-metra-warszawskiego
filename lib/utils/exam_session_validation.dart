import '../models/exam_question.dart';
import '../models/exam_session_snapshot.dart';

/// Czy przerwaną sesję da się bezpiecznie wznowić na AKTUALNEJ bazie pytań.
///
/// Migawka sesji trzyma tylko id pytań i wylosowaną kolejność odpowiedzi, a
/// leży w lokalnym magazynie bezterminowo — materiał egzaminu jest zaś
/// odświeżany z funkcji chmurowej po 7 dniach. Po usunięciu/przenumerowaniu
/// pytania albo zmianie liczby jego odpowiedzi wznowienie kończyło się
/// czerwonym ekranem (`_byId[...]!` / RangeError na options), bez
/// możliwości dokończenia ani sensownego komunikatu.
bool pausedSessionMatchesQuestions(ExamSessionSnapshot session, List<ExamQuestion> questions) {
  if (session.items.isEmpty) return false;
  if (session.currentIndex < 0 || session.currentIndex >= session.items.length) return false;
  final byId = {for (final q in questions) q.id: q};
  for (final item in session.items) {
    final question = byId[item.questionId];
    if (question == null) return false;
    final order = item.shuffledOptionOrder;
    if (order.length != question.options.length) return false;
    if (order.any((i) => i < 0 || i >= question.options.length)) return false;
  }
  return true;
}
