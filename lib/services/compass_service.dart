import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sensors_plus/sensors_plus.dart';

/// Namiar (kompas) z magnetometru, skompensowany o przechył telefonu przy
/// pomocy akcelerometru (zwykłego, NIE user-accelerometera — tu chodzi o
/// kierunek grawitacji, nie o ruch) — ten sam algorytm co
/// `SensorManager.getRotationMatrix`/`getOrientation` na Androidzie. Namiar
/// jest magnetyczny, nie geograficzny (nie korygujemy deklinacji) — celowo:
/// do wykrywania ŁUKÓW TORU liczy się względna zmiana namiaru w czasie, nie
/// jego bezwzględna wartość względem północy.
///
/// Zaobserwowane w terenie (patrz rozmowa z maszynistą): odczyty w tunelu są
/// czyste, każdy łuk toru daje wyraźną, powtarzalną zmianę wskazań — mimo
/// stalowej konstrukcji tunelu/torów, wbrew wcześniejszym obawom o
/// zakłócenia. To DLATEGO w ogóle ma sens ten serwis.
class CompassService {
  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<MagnetometerEvent>? _magSub;
  AccelerometerEvent? _lastAccel;

  final ValueNotifier<double?> headingDeg = ValueNotifier<double?>(null);

  /// Historia namiarów z ostatniego [curveWindow] — do wykrycia sumarycznej
  /// zmiany namiaru w krótkim czasie (łuk), a nie tylko próbka-do-próbki
  /// (szum/wibracje potrafią dać pojedynczy duży skok bez prawdziwego łuku).
  final List<({DateTime at, double heading})> _recent = [];

  /// Okno, w którym sumujemy zmianę namiaru, żeby uznać ją za łuk — publiczne,
  /// bo wywołujący (patrz MetroGeometryMapScreen) używa go do oszacowania,
  /// ile metrów skład mógł przejechać w trakcie wykrytego łuku.
  static const curveWindow = Duration(seconds: 3);

  /// Minimalna sumaryczna (ze znakiem, ale liczona z wartości bezwzględnej)
  /// zmiana namiaru w oknie, żeby uznać to za łuk, a nie szum/wibracje toru.
  static const double curveThresholdDeg = 8.0;

  /// Odstęp minimalny między kolejnymi zgłoszeniami łuku — łuk trwa
  /// zazwyczaj dłużej niż jedną próbkę, bez tego jeden fizyczny łuk
  /// zgłosiłby się wielokrotnie w trakcie jego trwania.
  static const Duration curveCooldown = Duration(seconds: 5);
  DateTime? _lastCurveEmittedAt;

  void Function(double signedBearingChangeDeg)? _onCurveDetected;

  bool get isActive => _magSub != null;

  /// [onUnavailable] — urządzenie nie ma magnetometru (np. Galaxy Tab A:
  /// sam akcelerometr, bez żyroskopu i kompasu). sensors_plus zgłasza wtedy
  /// NO_SENSOR; bez tego callbacku ekran pokazywał „Kompas: brak odczytu" w
  /// nieskończoność, jakby czekał na pierwszą próbkę.
  void start({
    void Function(double signedBearingChangeDeg)? onCurveDetected,
    void Function()? onUnavailable,
  }) {
    if (_magSub != null) return;
    _onCurveDetected = onCurveDetected;
    _recent.clear();
    _lastCurveEmittedAt = null;
    _lastAccel = null;

    _accelSub = accelerometerEventStream(samplingPeriod: SensorInterval.gameInterval).listen(
      (event) => _lastAccel = event,
      onError: (_) {},
      cancelOnError: true,
    );

    _magSub = magnetometerEventStream(samplingPeriod: SensorInterval.gameInterval).listen(
      (mag) {
        final accel = _lastAccel;
        if (accel == null) return; // jeszcze żadnej próbki grawitacji
        final heading = _computeHeading(accel, mag);
        if (heading == null) return;
        headingDeg.value = heading;
        _trackForCurveDetection(heading);
      },
      onError: (_) {
        stop();
        onUnavailable?.call();
      },
      cancelOnError: true,
    );
  }

  /// Standardowy algorytm: H = M×A (wschód), N = A×H (północ w płaszczyźnie
  /// poziomej), namiar = atan2(H.y, N.y) — działa niezależnie od przechyłu
  /// telefonu (nie zakłada leżenia płasko), więc pasuje do telefonu
  /// zamontowanego w uchwycie w kabinie pod dowolnym kątem. Null tylko przy
  /// zdegenerowanym wektorze (telefon dokładnie pionowo do pola
  /// magnetycznego — w praktyce nie zdarza się przy montażu w kabinie).
  double? _computeHeading(AccelerometerEvent a, MagnetometerEvent m) {
    var gx = a.x, gy = a.y, gz = a.z;
    final gNorm = sqrt(gx * gx + gy * gy + gz * gz);
    if (gNorm < 1e-6) return null;
    gx /= gNorm;
    gy /= gNorm;
    gz /= gNorm;

    // H = m × g (wschód)
    var hx = m.y * gz - m.z * gy;
    var hy = m.z * gx - m.x * gz;
    var hz = m.x * gy - m.y * gx;
    final hNorm = sqrt(hx * hx + hy * hy + hz * hz);
    if (hNorm < 1e-6) return null;
    hx /= hNorm;
    hy /= hNorm;
    hz /= hNorm;

    // N = g × H (północ w płaszczyźnie poziomej) — do namiaru potrzebna
    // tylko składowa .y (patrz atan2 niżej), reszta wektora się nie liczy.
    final ny = gz * hx - gx * hz;

    var heading = atan2(hy, ny) * 180 / pi;
    if (heading < 0) heading += 360;
    return heading;
  }

  void _trackForCurveDetection(double heading) {
    final now = DateTime.now();
    _recent.add((at: now, heading: heading));
    _recent.removeWhere((e) => now.difference(e.at) > curveWindow);
    if (_recent.length < 2) return;

    var total = 0.0;
    for (var i = 1; i < _recent.length; i++) {
      var d = _recent[i].heading - _recent[i - 1].heading;
      if (d > 180) d -= 360;
      if (d < -180) d += 360;
      total += d;
    }

    if (total.abs() < curveThresholdDeg) return;
    if (_lastCurveEmittedAt != null && now.difference(_lastCurveEmittedAt!) < curveCooldown) return;
    _lastCurveEmittedAt = now;
    _onCurveDetected?.call(total);
  }

  void stop() {
    _accelSub?.cancel();
    _accelSub = null;
    _magSub?.cancel();
    _magSub = null;
    _lastAccel = null;
    _recent.clear();
  }

  void dispose() {
    stop();
    headingDeg.dispose();
  }
}
