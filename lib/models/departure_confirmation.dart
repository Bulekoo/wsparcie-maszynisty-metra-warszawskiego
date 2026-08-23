class DepartureConfirmation {
  final int? id;
  final int runId;
  final int stopSequence;
  final String confirmationDate; // yyyy-MM-dd
  final int actualSeconds;
  final int deltaSeconds; // dodatnie = opóźnienie, ujemne = wyprzedzenie
  final String? shiftId;
  final String stationName;

  /// Dług/nadwyżka względem następstwa (docelowego odstępu do
  /// poprzedzającego składu), zgłoszony RĘCZNIE przez maszynistę na
  /// podstawie ekranu stacyjnego — jedynego miejsca, gdzie ta informacja
  /// jest w ogóle dostępna (apka nie ma dostępu do systemu sterowania
  /// ruchem, więc nie umie tego wyliczyć sama). Dodatnie = w tyle za
  /// następstwem, ujemne = z zapasem. Wypełniane WYŁĄCZNIE przy odjeździe
  /// z pierwszego prawdziwego przystanku kursu (Kabaty/Młociny na M1,
  /// analogicznie M2) w dzień — null we wszystkich innych przypadkach,
  /// w tym zawsze na kursach nocnych (patrz punctuality_clock_screen.dart,
  /// _followingDeltaSeconds).
  final int? followingDeficitSeconds;

  DepartureConfirmation({
    this.id,
    required this.runId,
    required this.stopSequence,
    required this.confirmationDate,
    required this.actualSeconds,
    required this.deltaSeconds,
    this.shiftId,
    this.stationName = '',
    this.followingDeficitSeconds,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'runId': runId,
        'stopSequence': stopSequence,
        'confirmationDate': confirmationDate,
        'actualSeconds': actualSeconds,
        'deltaSeconds': deltaSeconds,
        'shiftId': shiftId,
        'stationName': stationName,
        'followingDeficitSeconds': followingDeficitSeconds,
      };

  factory DepartureConfirmation.fromMap(Map<String, dynamic> map) => DepartureConfirmation(
        id: map['id'] as int?,
        runId: map['runId'] as int,
        stopSequence: map['stopSequence'] as int,
        confirmationDate: map['confirmationDate'] as String,
        actualSeconds: map['actualSeconds'] as int,
        deltaSeconds: map['deltaSeconds'] as int,
        shiftId: map['shiftId'] as String?,
        stationName: map['stationName'] as String? ?? '',
        followingDeficitSeconds: map['followingDeficitSeconds'] as int?,
      );
}
