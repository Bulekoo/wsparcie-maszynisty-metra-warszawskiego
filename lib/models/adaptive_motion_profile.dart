import '../services/motion_settings_service.dart';

/// Uczony w tle profil progów auto-wykrywania dla JEDNEGO modelu taboru
/// (`FleetTrain.modelGroup` — ru_old/alstom/ru_new/siemens/skoda). Trzyma
/// tylko sumy biegnące (nie listę próbek) — pamięć zawsze stała, niezależnie
/// od tego jak długo trwa nauka. Zasilany WYŁĄCZNIE z ręcznych potwierdzeń
/// odjazdu (patrz MotionDetectionService.recentPeak/lastQuietFloorPeak i
/// wywołanie w punctuality_clock_screen.dart) — nigdy z auto-wykryć, żeby
/// systematyczny błąd auto-wykrywania nie utrwalał sam siebie (ta sama
/// zasada co w MotionCalibrationService).
class AdaptiveMotionProfile {
  final int sampleCount;
  final double departurePeakSum;
  final double quietFloorPeakSum;

  const AdaptiveMotionProfile({
    this.sampleCount = 0,
    this.departurePeakSum = 0,
    this.quietFloorPeakSum = 0,
  });

  double get averageDeparturePeak =>
      sampleCount == 0 ? 0 : departurePeakSum / sampleCount;

  double get averageQuietFloor =>
      sampleCount == 0 ? 0 : quietFloorPeakSum / sampleCount;

  /// Ile próbek potrzeba, zanim wyliczonym wartościom można zaufać bardziej
  /// niż globalnym ustawieniom domyślnym — tyle samo, ile wymaga jednorazowy
  /// kreator kalibracji (MotionCalibrationService._requiredSamples).
  static const int minTrustedSamples = 3;

  bool get isTrusted => sampleCount >= minTrustedSamples;

  /// Sugerowana czułość — ta sama proporcja co w MotionCalibrationService
  /// (szczyt ruszenia razy 0.6), tylko liczona ze średniej z wielu jazd
  /// zamiast z jednorazowych 3 próbek.
  double get derivedSensitivity => (averageDeparturePeak.abs() * 0.6).clamp(
    MotionSettingsService.minSensitivity,
    MotionSettingsService.maxSensitivity,
  );

  /// Sugerowana tolerancja bezruchu — margines nad zaobserwowanym szumem
  /// postoju (nie sam szum, żeby nie odcinać granicznych próbek).
  double get derivedQuietTolerance => (averageQuietFloor.abs() * 1.5).clamp(
    MotionSettingsService.minQuietTolerance,
    MotionSettingsService.maxQuietTolerance,
  );

  AdaptiveMotionProfile withSample({
    required double departurePeak,
    required double quietFloorPeak,
  }) => AdaptiveMotionProfile(
    sampleCount: sampleCount + 1,
    departurePeakSum: departurePeakSum + departurePeak.abs(),
    quietFloorPeakSum: quietFloorPeakSum + quietFloorPeak.abs(),
  );

  Map<String, dynamic> toMap() => {
    'sampleCount': sampleCount,
    'departurePeakSum': departurePeakSum,
    'quietFloorPeakSum': quietFloorPeakSum,
  };

  factory AdaptiveMotionProfile.fromMap(Map<String, dynamic> map) =>
      AdaptiveMotionProfile(
        sampleCount: map['sampleCount'] as int? ?? 0,
        departurePeakSum: (map['departurePeakSum'] as num?)?.toDouble() ?? 0,
        quietFloorPeakSum:
            (map['quietFloorPeakSum'] as num?)?.toDouble() ?? 0,
      );
}
