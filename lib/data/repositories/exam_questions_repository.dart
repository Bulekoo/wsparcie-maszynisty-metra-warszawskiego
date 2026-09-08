import 'dart:convert';
import 'dart:typed_data';

import '../../models/exam_question.dart';
import '../../services/exam_material_service.dart';

/// Baza pytań egzaminu okresowego pobierana z funkcji chmurowej (patrz
/// ExamMaterialService) — wcześniej był to asset aplikacji, ale assety
/// Fluttera trafiają do builda webowego i dało się je pobrać bez logowania.
/// Dane są statyczne w obrębie sesji, więc po pierwszym wczytaniu zostają w
/// pamięci, tak jak w FleetRepository.
class ExamQuestionsRepository {
  static final _materialService = ExamMaterialService();
  static List<ExamQuestion>? _questions;
  static Map<String, Uint8List> _images = const {};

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

  /// Grafika pytania (patrz [ExamQuestion.imageName]) — bajty pobrane razem z
  /// pytaniami, bo obrazki też są materiałem wewnętrznym i nie mogą wisieć
  /// publicznie w buildzie webowym. Null, gdy pytanie nie ma grafiki albo gdy
  /// jej nie ma w pobranym zestawie.
  static Uint8List? imageBytes(String? name) => name == null ? null : _images[name];

  static Future<void> _ensureLoaded() async {
    if (_questions != null) return;
    final material = await _materialService.load();
    final data = json.decode(material.questionsJson) as Map<String, dynamic>;
    _questions = (data['questions'] as List)
        .map((q) => ExamQuestion.fromMap(q as Map<String, dynamic>))
        .toList();
    _images = material.images;
  }
}
