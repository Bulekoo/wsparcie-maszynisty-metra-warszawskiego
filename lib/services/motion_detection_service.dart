import 'dart:async';
import 'dart:math';

import 'package:sensors_plus/sensors_plus.dart';

import 'motion_settings_service.dart';

/// Eksperymentalne wykrywanie odjazdu na podstawie akcelerometru telefonu
/// (bez GPS — pod ziemią i tak nie działa). `userAccelerometerEventStream`
/// to już przyspieszenie LINIOWE (grawitacja odjęta przez system, wartości w
/// realnych m/s² — na Androidzie odpowiednik czujnika TYPE_LINEAR_ACCELERATION),
/// więc nie trzeba zmieniać samego czujnika. Prosta heurystyka progowa:
/// kilka kolejnych próbek z rzędu powyżej progu czułości = uznajemy, że
/// skład ruszył. Wymaga telefonu nieruchomo zamocowanego w kabinie i
/// realnych testów w terenie przed udostępnieniem szerszemu gronu
/// maszynistów.
class MotionDetectionService {
  StreamSubscription<UserAccelerometerEvent>? _sub;
  final List<double> _recentSamples = [];
  DateTime? _lastTrigger;

  static const _debounceSamples = 4;
  static const _cooldown = Duration(seconds: 20);

  bool get isActive => _sub != null;

  /// Wartość próbki brana pod uwagę przy progowaniu. [MotionAxis.magnitude]
  /// (`sqrt(x²+y²+z²)`) jest z definicji bez znaku — wektor nie ma
  /// kierunku — więc NIE odróżnia ruszenia od hamowania; to ograniczenie
  /// matematyczne, zostaje jako tryb "legacy" dla urządzeń, które go już
  /// używają. Dla pojedynczej osi zwracamy wartość ZE ZNAKIEM (bez `abs()`)
  /// — dopiero to pozwala progować tylko na przyspieszanie w jedną stronę,
  /// ignorując hamowanie (przeciwny znak). To, czy "do przodu" wychodzi na
  /// plus czy minus, zależy od sposobu zamontowania telefonu w kabinie i
  /// nie da się tego z góry założyć — stąd [axisInverted] w [start].
  double _sampleValue(UserAccelerometerEvent event, MotionAxis axis) {
    switch (axis) {
      case MotionAxis.magnitude:
        return sqrt(event.x * event.x + event.y * event.y + event.z * event.z);
      case MotionAxis.x:
        return event.x;
      case MotionAxis.y:
        return event.y;
      case MotionAxis.z:
        return event.z;
    }
  }

  void start({
    required double sensitivity,
    required void Function() onDepartureDetected,
    MotionAxis axis = MotionAxis.magnitude,
    bool axisInverted = false,
  }) {
    if (_sub != null) return;
    _recentSamples.clear();
    _sub = userAccelerometerEventStream(samplingPeriod: SensorInterval.gameInterval).listen(
      (event) {
        var value = _sampleValue(event, axis);
        if (axisInverted && axis != MotionAxis.magnitude) value = -value;
        _recentSamples.add(value);
        if (_recentSamples.length > _debounceSamples) {
          _recentSamples.removeAt(0);
        }
        if (_recentSamples.length < _debounceSamples) return;
        if (!_recentSamples.every((m) => m >= sensitivity)) return;

        final now = DateTime.now();
        if (_lastTrigger != null && now.difference(_lastTrigger!) < _cooldown) return;
        _lastTrigger = now;
        _recentSamples.clear();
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
    _recentSamples.clear();
  }

  void dispose() => stop();
}
