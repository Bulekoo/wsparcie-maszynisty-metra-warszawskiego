/// Ręczna korekta kolejności dwóch kursów na "Sytuacji ruchowej" —
/// używana, gdy rzeczywisty dyspozytor (bez dostępu do aplikacji) każe
/// jednemu składowi wyprzedzić drugi na stacji końcowej (np. bo ten drugi
/// ma awarię). Instruktor/administrator odzwierciedla to ręcznie, zamieniając
/// miejscami pozycję/opóźnienie obu kursów na ekranie — bez zmiany, który
/// fizyczny skład jedzie jako który obieg.
class TrainOrderSwap {
  final String line;
  final String confirmationDate; // yyyy-MM-dd
  final String obiegA;
  final String obiegB;
  final int swappedAtSeconds;
  final String reporterId;
  final String reporterName;

  TrainOrderSwap({
    required this.line,
    required this.confirmationDate,
    required this.obiegA,
    required this.obiegB,
    required this.swappedAtSeconds,
    required this.reporterId,
    required this.reporterName,
  });

  /// Deterministyczny klucz dokumentu — para obiegów posortowana
  /// alfabetycznie, żeby zamiana A↔B i B↔A trafiały w ten sam dokument.
  static String docIdFor(String line, String confirmationDate, String obiegA, String obiegB) {
    final sorted = [obiegA, obiegB]..sort();
    return [line, confirmationDate, sorted[0], sorted[1]].join('_');
  }

  String get docId => docIdFor(line, confirmationDate, obiegA, obiegB);

  Map<String, dynamic> toFirestore() => {
        'line': line,
        'confirmationDate': confirmationDate,
        'obiegA': obiegA,
        'obiegB': obiegB,
        'swappedAtSeconds': swappedAtSeconds,
        'reporterId': reporterId,
        'reporterName': reporterName,
      };

  factory TrainOrderSwap.fromFirestore(Map<String, dynamic> data) => TrainOrderSwap(
        line: data['line'] as String,
        confirmationDate: data['confirmationDate'] as String,
        obiegA: data['obiegA'] as String,
        obiegB: data['obiegB'] as String,
        swappedAtSeconds: data['swappedAtSeconds'] as int,
        reporterId: data['reporterId'] as String? ?? '',
        reporterName: data['reporterName'] as String? ?? '',
      );
}
