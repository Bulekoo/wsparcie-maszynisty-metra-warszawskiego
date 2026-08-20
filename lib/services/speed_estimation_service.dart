import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sensors_plus/sensors_plus.dart';

import 'motion_settings_service.dart';

/// Orientacyjna prędkość z podwójnego całkowania przyspieszenia liniowego
/// z akcelerometru (bez GPS — pod ziemią i tak nie działa, patrz
/// MotionDetectionService). To CELOWO nie jest dokładny pomiar: bez
/// zewnętrznej korekty (GPS/koło) błąd narasta z czasem, więc jedynym
/// realnym sposobem trzymania go w ryzach jest zerowanie w chwilach, gdy
/// prędkość NA PEWNO wynosi 0 — patrz [resetVelocity], wołane przez ekran
/// wywołujący przy każdym potwierdzonym odjeździe (skład stał na stacji
/// tuż wcześniej).
class SpeedEstimationService {
  StreamSubscription<UserAccelerometerEvent>? _sub;
  DateTime? _lastSampleAt;
  double _velocityMps = 0;

  /// Ciągle aktualizowany szacunek spoczynkowego przesunięcia zera czujnika
  /// (montaż telefonu rzadko daje idealne 0 nawet w bezruchu) — bez tego
  /// nawet niewielki, stały błąd odczytu w kierunku "hamowania" narasta w
  /// całkowaniu bez końca i w kilka sekund zjada całą prędkość zdobytą przy
  /// rozruchu (dokładnie zaobserwowany błąd: prędkość rosła przy
  /// przyspieszaniu, po czym niemal od razu spadała do zera — [_velocityMps]
  /// jest przycięte do >= 0, więc ciągły dryf w dół po prostu "utyka" na
  /// zerze zamiast być widoczny jako narastający błąd). Aktualizowany WOLNO
  /// (mała waga) i tylko z próbek bliskich ciszy (patrz [_biasQuietBand],
  /// SZERSZE niż [_noiseDeadband] celowo — ma obejmować też drobny szum w
  /// trakcie wybiegu), żeby nie "uczyć się" prawdziwego ruchu jako
  /// przesunięcia zera.
  double _biasEstimate = 0;
  static const double _biasQuietBand = 0.15;
  static const double _biasLearnRate = 0.01;

  /// Szum czujnika poniżej tej wartości bezwzględnej (PO odjęciu
  /// [_biasEstimate]) jest ignorowany (nie całkowany) — spowalnia narastanie
  /// dryfu w trakcie postoju.
  static const double _noiseDeadband = 0.05;

  /// Czysto sanitarny sufit na wynik całkowania — nie ma fizycznego
  /// znaczenia (żaden pociąg metra tyle nie jedzie), chroni tylko przed
  /// absurdalnym odczytem po długim czasie bez resetu.
  static const double _maxPlausibleMps = 40;

  final ValueNotifier<double> velocityMps = ValueNotifier<double>(0);

  bool get isActive => _sub != null;

  /// Wymaga konkretnej osi ze znakiem — [MotionAxis.magnitude] jest bez
  /// znaku (`sqrt(x²+y²+z²)`), więc nie da się nią odróżnić przyspieszania
  /// od hamowania, a bez tego całkowanie nie ma sensu (patrz identyczne
  /// ograniczenie opisane w MotionDetectionService._sampleValue).
  void start({required MotionAxis axis, required bool axisInverted}) {
    if (_sub != null || axis == MotionAxis.magnitude) return;
    _lastSampleAt = null;
    _biasEstimate = 0;
    _sub = userAccelerometerEventStream(samplingPeriod: SensorInterval.gameInterval).listen(
      (event) {
        var raw = switch (axis) {
          MotionAxis.x => event.x,
          MotionAxis.y => event.y,
          MotionAxis.z => event.z,
          MotionAxis.magnitude => 0.0,
        };
        if (axisInverted) raw = -raw;

        if (raw.abs() < _biasQuietBand) {
          _biasEstimate = _biasEstimate * (1 - _biasLearnRate) + raw * _biasLearnRate;
        }
        final value = raw - _biasEstimate;

        final now = DateTime.now();
        final lastSampleAt = _lastSampleAt;
        _lastSampleAt = now;
        if (lastSampleAt == null) return; // brak dt dla pierwszej próbki

        if (value.abs() < _noiseDeadband) return;
        final dtSeconds = now.difference(lastSampleAt).inMicroseconds / 1e6;
        // Zweryfikowane w ruchu: dla osi/inwersji skalibrowanej pod próg
        // MotionDetectionService dodatnia wartość odpowiada tu HAMOWANIU, nie
        // przyspieszaniu (0 przy rozruchu, rosnąco przy hamowaniu) — stąd
        // znak przeciwny względem [value] tylko w tym całkowaniu.
        _velocityMps = (_velocityMps - value * dtSeconds).clamp(
          0,
          _maxPlausibleMps,
        );
        velocityMps.value = _velocityMps;
      },
      onError: (_) {
        // Czujnik niedostępny na tej platformie (np. web/desktop) — po prostu nic nie rób.
        stop();
      },
      cancelOnError: true,
    );
  }

  /// Woła ekran wywołujący w chwili, gdy prędkość NA PEWNO wynosi 0 —
  /// jedyny sposób trzymania dryfu w ryzach bez GPS/koła jako korekty.
  /// CELOWO nie zeruje [_biasEstimate] — to osobny, wolno aktualizowany
  /// szacunek przesunięcia zera czujnika (montaż telefonu), nie prędkości;
  /// wyzerowanie go razem z prędkością zgubiłoby dopiero co nauczoną korektę
  /// tuż przed kolejnym ruszeniem, kiedy jest najbardziej aktualna.
  void resetVelocity() {
    _velocityMps = 0;
    velocityMps.value = 0;
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    _lastSampleAt = null;
  }

  void dispose() {
    stop();
    velocityMps.dispose();
  }
}
