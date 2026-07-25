/// Jedna zagregowana próbka (2-sekundowy koszyk) przyspieszenia z trwającej
/// służby — surowe dane lokalne pod wykres płynności jazdy (patrz
/// ShiftMotionSamplingService). Magnitude = `sqrt(x²+y²+z²)`, bez znaku
/// (tu interesuje nas SIŁA szarpnięcia/przyspieszenia, nie kierunek).
class ShiftMotionSample {
  final String shiftId;
  final int timestampMs;
  final double avgMagnitude;
  final double minMagnitude;
  final double maxMagnitude;

  const ShiftMotionSample({
    required this.shiftId,
    required this.timestampMs,
    required this.avgMagnitude,
    required this.minMagnitude,
    required this.maxMagnitude,
  });

  Map<String, dynamic> toMap() => {
        'shiftId': shiftId,
        'timestampMs': timestampMs,
        'avgMagnitude': avgMagnitude,
        'minMagnitude': minMagnitude,
        'maxMagnitude': maxMagnitude,
      };

  factory ShiftMotionSample.fromMap(Map<String, dynamic> map) => ShiftMotionSample(
        shiftId: map['shiftId'] as String,
        timestampMs: map['timestampMs'] as int,
        avgMagnitude: (map['avgMagnitude'] as num).toDouble(),
        minMagnitude: (map['minMagnitude'] as num).toDouble(),
        maxMagnitude: (map['maxMagnitude'] as num).toDouble(),
      );
}
