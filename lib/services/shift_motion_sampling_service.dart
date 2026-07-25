import 'dart:async';
import 'dart:math';

import 'package:sensors_plus/sensors_plus.dart';

import '../data/repositories/shift_motion_sample_repository.dart';
import '../models/shift_motion_sample.dart';

/// Nagrywa przyspieszenie w tle podczas trwającej służby, niezależnie od
/// eksperymentalnego auto-wykrywania odjazdu (strumień akcelerometru jest
/// broadcast — oba mogą nasłuchiwać naraz, patrz MotionCalibrationService).
/// Tylko na pierwszym planie (tak jak reszta czujników w tej appce — brak
/// usługi w tle), więc wykres będzie miał luki, gdy telefon jest zablokowany
/// w trakcie służby — akceptowalne, patrz ShiftProvider.
///
/// Agreguje surowe próbki w 2-sekundowe koszyki (avg/min/max magnitude) — bez
/// tego kilkugodzinna służba dawałaby dziesiątki tysięcy wierszy w SQLite bez
/// żadnej dodatkowej czytelności na wykresie.
class ShiftMotionSamplingService {
  final _repository = ShiftMotionSampleRepository();
  StreamSubscription<UserAccelerometerEvent>? _sub;
  static const _bucketDuration = Duration(seconds: 2);

  String? _shiftId;
  DateTime? _bucketStart;
  final List<double> _bucketValues = [];

  bool get isActive => _sub != null;

  void start(String shiftId) {
    if (_sub != null) return;
    _shiftId = shiftId;
    _bucketStart = null;
    _bucketValues.clear();
    _sub = userAccelerometerEventStream(samplingPeriod: SensorInterval.normalInterval).listen(
      (event) {
        final magnitude = sqrt(event.x * event.x + event.y * event.y + event.z * event.z);
        final now = DateTime.now();
        _bucketStart ??= now;
        if (now.difference(_bucketStart!) >= _bucketDuration) {
          _flushBucket();
          _bucketStart = now;
        }
        _bucketValues.add(magnitude);
      },
      onError: (_) => stop(),
      cancelOnError: true,
    );
  }

  void _flushBucket() {
    if (_bucketValues.isEmpty || _shiftId == null || _bucketStart == null) return;
    final avg = _bucketValues.reduce((a, b) => a + b) / _bucketValues.length;
    final min = _bucketValues.reduce((a, b) => a < b ? a : b);
    final max = _bucketValues.reduce((a, b) => a > b ? a : b);
    unawaited(
      _repository.insertSample(
        ShiftMotionSample(
          shiftId: _shiftId!,
          timestampMs: _bucketStart!.millisecondsSinceEpoch,
          avgMagnitude: avg,
          minMagnitude: min,
          maxMagnitude: max,
        ),
      ),
    );
    _bucketValues.clear();
  }

  void stop() {
    _flushBucket();
    _sub?.cancel();
    _sub = null;
    _shiftId = null;
    _bucketStart = null;
    _bucketValues.clear();
  }

  void dispose() => stop();
}
