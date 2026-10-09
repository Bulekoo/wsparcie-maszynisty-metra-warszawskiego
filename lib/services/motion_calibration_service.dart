import 'dart:async';

import 'package:sensors_plus/sensors_plus.dart';

import 'linear_acceleration_stream.dart';

import 'motion_settings_service.dart';

/// Wynik zebrania 3 próbek kalibracji: sugerowany próg czułości (m/s²,
/// zawsze dodatni, niezależnie od orientacji montażu) i to, czy odczyty na
/// wybranej osi trzeba odwracać, żeby ruszenie zawsze wychodziło na plus.
class CalibrationSuggestion {
  final double sensitivity;
  final bool axisInverted;

  const CalibrationSuggestion({required this.sensitivity, required this.axisInverted});
}

/// Zbiera dane do kalibracji progu auto-wykrywania na podstawie prawdziwych,
/// RĘCZNIE potwierdzonych odjazdów (nie auto — inaczej uczylibyśmy się na
/// błędach samego siebie). Działa niezależnie od [MotionDetectionService]
/// (strumień akcelerometru jest broadcast, oba mogą nasłuchiwać naraz):
/// trzyma krótki bufor czasowy próbek ze znakiem, a w chwili ręcznego
/// potwierdzenia bierze z niego szczyt jako próbkę kalibracyjną — maszynista
/// nie musi robić nic dodatkowego poza normalnym potwierdzaniem odjazdu 3
/// razy z włączonym trybem kalibracji.
class MotionCalibrationService {
  StreamSubscription<UserAccelerometerEvent>? _sub;
  final List<({DateTime time, double value})> _buffer = [];
  final List<double> _samples = [];

  static const _bufferWindow = Duration(milliseconds: 2500);
  static const _requiredSamples = 3;
  static const _thresholdFraction = 0.6;

  bool get isActive => _sub != null;
  List<double> get samples => List.unmodifiable(_samples);
  bool get isComplete => _samples.length >= _requiredSamples;

  /// Null dopóki niekompletne. Jeśli znaki 3 próbek są niespójne (mieszanka
  /// dodatnich/ujemnych — telefon prawdopodobnie poruszył się przypadkiem
  /// podczas jednej z prób), zwraca null mimo kompletu — patrz
  /// [hasInconsistentSigns], żeby UI mogło poprosić o powtórzenie próbki
  /// zamiast uśredniać szum.
  CalibrationSuggestion? get suggestion {
    if (!isComplete || hasInconsistentSigns) return null;
    // hasInconsistentSigns already guarantees every sample shares one sign.
    final positive = _samples.first > 0;
    final normalized = positive ? _samples : _samples.map((s) => -s).toList();
    final average = normalized.reduce((a, b) => a + b) / normalized.length;
    final rawSensitivity = average * _thresholdFraction;
    final clamped = rawSensitivity.clamp(MotionSettingsService.minSensitivity, MotionSettingsService.maxSensitivity);
    return CalibrationSuggestion(sensitivity: clamped, axisInverted: !positive);
  }

  bool get hasInconsistentSigns {
    if (_samples.length < _requiredSamples) return false;
    final positiveCount = _samples.where((s) => s > 0).length;
    return positiveCount != 0 && positiveCount != _samples.length;
  }

  /// Indeks próbki "mniejszościowej" pod względem znaku, gdy [hasInconsistentSigns]
  /// — z 3 próbek podział zawsze wychodzi 2 na 1, więc to zawsze dokładnie
  /// jeden indeks. Pozwala UI zaproponować powtórzenie tylko TEJ próbki
  /// zamiast kasować cały komplet.
  List<int> get inconsistentSampleIndices {
    if (!hasInconsistentSigns) return const [];
    final positiveCount = _samples.where((s) => s > 0).length;
    final minoritySign = positiveCount < _samples.length - positiveCount;
    return [
      for (var i = 0; i < _samples.length; i++)
        if ((_samples[i] > 0) == minoritySign) i,
    ];
  }

  /// Usuwa jedną próbkę (np. wskazaną przez [inconsistentSampleIndices]),
  /// zostawiając pozostałe — kolejne [recordManualConfirmationSample] znów
  /// uzupełni skład do 3.
  void removeSampleAt(int index) {
    if (index < 0 || index >= _samples.length) return;
    _samples.removeAt(index);
  }

  void start(MotionAxis axis) {
    if (_sub != null || axis == MotionAxis.magnitude) return;
    _buffer.clear();
    _sub = linearAccelerationStream(samplingPeriod: SensorInterval.gameInterval).listen(
      (event) {
        final value = switch (axis) {
          MotionAxis.x => event.x,
          MotionAxis.y => event.y,
          MotionAxis.z => event.z,
          MotionAxis.magnitude => 0.0,
        };
        final now = DateTime.now();
        _buffer.add((time: now, value: value));
        _buffer.removeWhere((s) => now.difference(s.time) > _bufferWindow);
      },
      onError: (_) => stop(),
      cancelOnError: true,
    );
  }

  /// Wywoływane wyłącznie przy RĘCZNYM potwierdzeniu odjazdu (nigdy przy
  /// auto:true) w trakcie trwającej kalibracji — bierze z ostatnich ~2,5s
  /// próbkę o największej wartości bezwzględnej jako szczyt ruszenia.
  void recordManualConfirmationSample() {
    if (_buffer.isEmpty || isComplete) return;
    final peak = _buffer.reduce((a, b) => a.value.abs() >= b.value.abs() ? a : b);
    _samples.add(peak.value);
    _buffer.clear();
  }

  void reset() {
    _samples.clear();
    _buffer.clear();
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    _buffer.clear();
  }

  void dispose() => stop();
}
