/// Potwierdzenie odjazdu współdzielone przez Firestore — używane do
/// budowania widoku "Sytuacja ruchowa", żeby pokazać pozycje kursów na
/// podstawie zgłoszeń od wszystkich maszynistów, nie tylko z tego urządzenia.
///
/// Kurs jest identyfikowany naturalnym kluczem (linia/typ dnia/numer
/// obiegu/godzina startu), a nie lokalnym id z SQLite — te id są przypisywane
/// niezależnie na każdym urządzeniu podczas zasiewania bazy i nie są ze sobą
/// spójne między urządzeniami.
class RunConfirmation {
  final String line;
  final String dayType;
  final String obiegNumber;
  final bool isNight;
  final int runStartSeconds;
  final int stopSequence;
  final String stationCode;
  final String stationName;
  final String confirmationDate; // yyyy-MM-dd
  final int actualSeconds;
  final int deltaSeconds;
  final String reporterId;
  final String reporterName;

  RunConfirmation({
    required this.line,
    required this.dayType,
    required this.obiegNumber,
    required this.isNight,
    required this.runStartSeconds,
    required this.stopSequence,
    required this.stationCode,
    required this.stationName,
    required this.confirmationDate,
    required this.actualSeconds,
    required this.deltaSeconds,
    required this.reporterId,
    required this.reporterName,
  });

  /// Deterministyczny klucz dokumentu — kolejne potwierdzenie tego samego
  /// przystanku tego samego kursu tego samego dnia nadpisuje poprzednie,
  /// tak jak lokalny unikalny indeks w SQLite.
  String get docId => [
        line,
        dayType,
        obiegNumber,
        isNight ? 'noc' : 'dzien',
        runStartSeconds,
        stopSequence,
        confirmationDate,
      ].join('_');

  Map<String, dynamic> toFirestore() => {
        'line': line,
        'dayType': dayType,
        'obiegNumber': obiegNumber,
        'isNight': isNight,
        'runStartSeconds': runStartSeconds,
        'stopSequence': stopSequence,
        'stationCode': stationCode,
        'stationName': stationName,
        'confirmationDate': confirmationDate,
        'actualSeconds': actualSeconds,
        'deltaSeconds': deltaSeconds,
        'reporterId': reporterId,
        'reporterName': reporterName,
      };

  factory RunConfirmation.fromFirestore(Map<String, dynamic> data) => RunConfirmation(
        line: data['line'] as String,
        dayType: data['dayType'] as String,
        obiegNumber: data['obiegNumber'] as String,
        isNight: data['isNight'] as bool? ?? false,
        runStartSeconds: data['runStartSeconds'] as int,
        stopSequence: data['stopSequence'] as int,
        stationCode: data['stationCode'] as String,
        stationName: data['stationName'] as String? ?? '',
        confirmationDate: data['confirmationDate'] as String,
        actualSeconds: data['actualSeconds'] as int,
        deltaSeconds: data['deltaSeconds'] as int,
        reporterId: data['reporterId'] as String? ?? '',
        reporterName: data['reporterName'] as String? ?? '',
      );
}
