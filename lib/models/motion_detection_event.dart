/// Zdarzenie auto-wykrycia odjazdu (akcelerometr albo, w przyszłości, beacon
/// BLE) — współdzielone przez Firestore wyłącznie do wglądu administratora
/// (kafelek monitoringu auto-wykrywania), nie do budowania "Sytuacji
/// ruchowej" (tym zajmuje się RunConfirmation). Generyczne względem metody:
/// [params] trzyma surowe parametry użyte przy danym wykryciu (dla
/// akcelerometru np. {sensitivity, axis, axisInverted}, dla BLE np.
/// {beaconMatchIdentifier, track}), żeby nie trzeba było zmieniać schematu
/// przy dodawaniu kolejnej metody.
class MotionDetectionEvent {
  final String method; // 'accelerometer' | 'ble'
  final String line;
  final String dayType;
  final String obiegNumber;
  final bool isNight;
  final int runStartSeconds;
  final int stopSequence;
  final String stationCode;
  final String stationName;
  final String confirmationDate; // yyyy-MM-dd
  final int detectedAtSeconds;
  final int deltaSeconds;
  final String reporterId;
  final String reporterName;
  final Map<String, dynamic> params;
  final bool wasLaterCorrected;

  MotionDetectionEvent({
    required this.method,
    required this.line,
    required this.dayType,
    required this.obiegNumber,
    required this.isNight,
    required this.runStartSeconds,
    required this.stopSequence,
    required this.stationCode,
    required this.stationName,
    required this.confirmationDate,
    required this.detectedAtSeconds,
    required this.deltaSeconds,
    required this.reporterId,
    required this.reporterName,
    this.params = const {},
    this.wasLaterCorrected = false,
  });

  /// Deterministyczny klucz dokumentu — kolejne auto-wykrycie tego samego
  /// przystanku tego samego kursu tego samego dnia tą samą metodą nadpisuje
  /// poprzednie (ten sam wzorzec co RunConfirmation.docId).
  String get docId => [
        line,
        dayType,
        obiegNumber,
        isNight ? 'noc' : 'dzien',
        runStartSeconds,
        stopSequence,
        confirmationDate,
        method,
      ].join('_');

  Map<String, dynamic> toFirestore() => {
        'method': method,
        'line': line,
        'dayType': dayType,
        'obiegNumber': obiegNumber,
        'isNight': isNight,
        'runStartSeconds': runStartSeconds,
        'stopSequence': stopSequence,
        'stationCode': stationCode,
        'stationName': stationName,
        'confirmationDate': confirmationDate,
        'detectedAtSeconds': detectedAtSeconds,
        'deltaSeconds': deltaSeconds,
        'reporterId': reporterId,
        'reporterName': reporterName,
        'params': params,
        'wasLaterCorrected': wasLaterCorrected,
      };

  factory MotionDetectionEvent.fromFirestore(Map<String, dynamic> data) => MotionDetectionEvent(
        method: data['method'] as String? ?? 'accelerometer',
        line: data['line'] as String,
        dayType: data['dayType'] as String,
        obiegNumber: data['obiegNumber'] as String,
        isNight: data['isNight'] as bool? ?? false,
        runStartSeconds: data['runStartSeconds'] as int,
        stopSequence: data['stopSequence'] as int,
        stationCode: data['stationCode'] as String,
        stationName: data['stationName'] as String? ?? '',
        confirmationDate: data['confirmationDate'] as String,
        detectedAtSeconds: data['detectedAtSeconds'] as int,
        deltaSeconds: data['deltaSeconds'] as int,
        reporterId: data['reporterId'] as String? ?? '',
        reporterName: data['reporterName'] as String? ?? '',
        params: Map<String, dynamic>.from((data['params'] as Map?) ?? {}),
        wasLaterCorrected: data['wasLaterCorrected'] as bool? ?? false,
      );
}
