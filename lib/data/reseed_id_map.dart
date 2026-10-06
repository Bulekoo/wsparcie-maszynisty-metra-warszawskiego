/// Mapa "stare id kursu → ten sam kurs po ponownym zasiewie".
///
/// Przy podbiciu `SeedData._schedulesVersion` wiersze train_runs są kasowane
/// i wstawiane od nowa, a tabela ma AUTOINCREMENT — bez tej mapy każdy kurs
/// dostawał NOWE id, podczas gdy aktywna służba, lokalne potwierdzenia
/// odjazdów (DepartureConfirmation.runId), zapisana przerwa
/// (ActiveBreak.runId) i oczekujące zdarzenia auto-wykrycia trzymały STARE.
/// Każda poprawka danych rozkładu gubiła więc maszyniście wszystko, co
/// potwierdził tego dnia, i cofała zegar do nominalnego obiegu z płachty.
///
/// Kurs identyfikujemy naturalnym kluczem (linia, typ dnia, obieg, godzina
/// startu) — tym samym, którego RunConfirmation używa między urządzeniami,
/// bo tam id z SQLite też się nie zgadzają. Dwa kursy o identycznym kluczu
/// (nie powinno się zdarzyć, ale dane to dane) dostają stare id w kolejności
/// wstawiania.
class ReseedIdMap {
  final Map<String, List<int>> _ids = {};

  static String runKey({
    required String lineName,
    required String dayType,
    required String obiegNumber,
    required int? startSeconds,
  }) =>
      '$lineName|$dayType|$obiegNumber|$startSeconds';

  void remember(String key, int id) => (_ids[key] ??= []).add(id);

  /// Zdejmuje najstarsze zapamiętane id dla [key]; null, gdy kursu wcześniej
  /// nie było (nowy kurs w rozkładzie dostaje zwykłe, nowe id).
  int? take(String key) {
    final list = _ids[key];
    if (list == null || list.isEmpty) return null;
    return list.removeAt(0);
  }

  bool get isEmpty => _ids.values.every((l) => l.isEmpty);
}
