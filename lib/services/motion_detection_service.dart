import 'dart:async';
import 'dart:math';

import 'package:sensors_plus/sensors_plus.dart';

import 'motion_settings_service.dart';

/// Eksperymentalne wykrywanie odjazdu na podstawie akcelerometru telefonu
/// (bez GPS — pod ziemią i tak nie działa). Prosta heurystyka progowa:
/// kilka kolejnych próbek przyspieszenia (bez grawitacji) powyżej progu
/// czułości z rzędu = uznajemy, że skład ruszył. Wymaga telefonu
/// nieruchomo zamocowanego w kabinie i realnych testów w terenie przed
/// udostępnieniem szerszemu gronu maszynistów.
class MotionDetectionService {
  StreamSubscription<UserAccelerometerEvent>? _sub;
  final List<double> _recentMagnitudes = [];
  DateTime? _lastTrigger;

  static const _debounceSamples = 4;
  static const _cooldown = Duration(seconds: 20);

  bool get isActive => _sub != null;

  /// Wartość próbki brana pod uwagę przy progowaniu: suma wszystkich osi
  /// (niezależna od orientacji telefonu) albo wartość bezwzględna jednej,
  /// wybranej osi (wymaga stałego, znanego montażu telefonu w kabinie).
  double _sampleValue(UserAccelerometerEvent event, MotionAxis axis) {
    switch (axis) {
      case MotionAxis.magnitude:
        return sqrt(event.x * event.x + event.y * event.y + event.z * event.z);
      case MotionAxis.x:
        return event.x.abs();
      case MotionAxis.y:
        return event.y.abs();
      case MotionAxis.z:
        return event.z.abs();
    }
  }

  void start({
    required double sensitivity,
    required void Function() onDepartureDetected,
    MotionAxis axis = MotionAxis.magnitude,
  }) {
    if (_sub != null) return;
    _recentMagnitudes.clear();
    _sub = userAccelerometerEventStream(samplingPeriod: SensorInterval.gameInterval).listen(
      (event) {
        final magnitude = _sampleValue(event, axis);
        _recentMagnitudes.add(magnitude);
        if (_recentMagnitudes.length > _debounceSamples) {
          _recentMagnitudes.removeAt(0);
        }
        if (_recentMagnitudes.length < _debounceSamples) return;
        if (!_recentMagnitudes.every((m) => m >= sensitivity)) return;

        final now = DateTime.now();
        if (_lastTrigger != null && now.difference(_lastTrigger!) < _cooldown) return;
        _lastTrigger = now;
        _recentMagnitudes.clear();
        onDepartureDetected();
      },
      onError: (_) {
        // Czujnik niedostępny na tej platformie (np. web/desktop) — po prostu nic nie rób.
        stop();
      },
      cancelOnError: true,
    );
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    _recentMagnitudes.clear();
  }

  void dispose() => stop();
}
