import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sensors_plus/sensors_plus.dart';

import 'linear_acceleration_stream.dart';
import 'motion_settings_service.dart';

/// Orientacyjna prędkość z podwójnego całkowania przyspieszenia liniowego
/// z akcelerometru (bez GPS — pod ziemią i tak nie działa, patrz
/// MotionDetectionService). To CELOWO nie jest dokładny pomiar: bez
/// zewnętrznej korekty (GPS/koło) błąd narasta z czasem, więc jedynym
/// realnym sposobem trzymania go w ryzach jest korekta w chwilach, gdy
/// prędkość jest znana w przybliżeniu — patrz [resetVelocity], wołane
/// przez ekran wywołujący przy każdym potwierdzonym odjeździe (skład
/// stał na stacji chwilę wcześniej, ale JUŻ jedzie w momencie samego
/// potwierdzenia — patrz [_typicalSpeedAtConfirmMps]).
class SpeedEstimationService {
  StreamSubscription<UserAccelerometerEvent>? _sub;
  DateTime? _lastSampleAt;
  double _velocityMps = 0;

  /// Całka prędkości po czasie — [_velocityMps] jest już przycięte do >= 0
  /// (patrz komentarz przy nim), więc to zwykła, monotonicznie rosnąca suma,
  /// bez dodatkowej obsługi znaku. Wyłącznie do zgrubnego, poglądowego
  /// sprawdzenia "mniej więcej gdzie jest skład" (patrz ekran administratora
  /// z testem pozycjonowania) — nie do żadnej logiki wykrywania.
  double _distanceMeters = 0;
  final ValueNotifier<double> distanceMeters = ValueNotifier<double>(0);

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

  /// Ostatnia próbka z WYRAŹNYM sygnałem ruchu (`value` — a więc już PO
  /// odjęciu [_biasEstimate] — powyżej [_clearMotionBand], znacznie szerzej
  /// niż [_biasQuietBand]) — zaobserwowany błąd: pod koniec rozpędzania,
  /// gdy przyspieszenie faktycznie zbiega do zera, próbki na chwilę wpadają
  /// w [_biasQuietBand] jeszcze zanim skład naprawdę jedzie ustabilizowaną
  /// prędkością — nauczenie się wtedy [_biasEstimate] "zjada" bieżącą
  /// prędkość w kolejnych sekundach kolejnej, prawdziwie spokojnej jazdy
  /// (obserwowany objaw: prędkość wraca do zera 10-20 s po zakończeniu
  /// przyspieszania, mimo braku hamowania). [_biasCooldown] po takiej
  /// próbce wstrzymuje uczenie się zera, żeby dać temu przejściu czas się
  /// ustabilizować.
  DateTime? _lastClearMotionAt;
  static const double _clearMotionBand = 0.35;
  static const Duration _biasCooldown = Duration(seconds: 4);

  /// Szum czujnika poniżej tej wartości bezwzględnej (PO odjęciu
  /// [_biasEstimate]) jest ignorowany (nie całkowany) — spowalnia narastanie
  /// dryfu w trakcie postoju.
  static const double _noiseDeadband = 0.05;

  /// Kierunek "do przodu" na skalibrowanej osi — celowo NIE zakładany z góry
  /// jako stała konwencja (np. "dodatnie = przyspieszanie"): to, czy
  /// przyspieszanie wychodzi na plus czy minus, zależy od zamontowania
  /// telefonu i bywa różne nawet po kalibracji axisInverted (potwierdzone w
  /// praktyce błędem: prędkość ROSŁA przy hamowaniu, malała przy
  /// przyspieszaniu — dokładnie odwrotny znak od tego, co zakładał
  /// wcześniejszy, sztywno wpisany komentarz w tym pliku). Ustalany
  /// EMPIRYCZNIE z pierwszych [_signCalibrationWindow] po każdym
  /// [resetVelocity] — to jedyny moment, kiedy wiadomo na pewno, że
  /// odczytywany ruch to przyspieszanie (skład właśnie odjeżdża ze stacji,
  /// gdzie przed chwilą stał). W tym oknie próbki są zbierane, ale NIE
  /// całkowane — dopiero po ustaleniu znaku.
  double? _forwardSign;
  DateTime? _signCalibrationStartedAt;
  double _signCalibrationSum = 0;
  static const Duration _signCalibrationWindow = Duration(seconds: 2);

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
    _lastClearMotionAt = null;
    _forwardSign = null;
    _signCalibrationStartedAt = DateTime.now();
    _signCalibrationSum = 0;
    // Przez linearAccelerationStream, nie wprost userAccelerometerEventStream —
    // na urządzeniu bez żyroskopu (Galaxy Tab A) właściwego czujnika nie ma
    // i test pozycjonowania po cichu stał na zerze.
    _sub = linearAccelerationStream(samplingPeriod: SensorInterval.gameInterval).listen(
      (event) {
        var raw = switch (axis) {
          MotionAxis.x => event.x,
          MotionAxis.y => event.y,
          MotionAxis.z => event.z,
          MotionAxis.magnitude => 0.0,
        };
        if (axisInverted) raw = -raw;

        final now = DateTime.now();

        // Nie ucz się zera w [_biasCooldown] po ostatniej wyraźnej próbce
        // ruchu — patrz doc-comment [_lastClearMotionAt].
        final coolingDown =
            _lastClearMotionAt != null && now.difference(_lastClearMotionAt!) < _biasCooldown;
        if (raw.abs() < _biasQuietBand && !coolingDown) {
          _biasEstimate = _biasEstimate * (1 - _biasLearnRate) + raw * _biasLearnRate;
        }
        final value = raw - _biasEstimate;
        if (value.abs() >= _clearMotionBand) _lastClearMotionAt = now;

        if (_forwardSign == null) {
          final calibrationStart = _signCalibrationStartedAt!;
          if (now.difference(calibrationStart) < _signCalibrationWindow) {
            if (value.abs() >= _noiseDeadband) _signCalibrationSum += value;
            _lastSampleAt = now;
            return;
          }
          // Okno minęło — ustal znak z tego, co zebraliśmy. Brak wyraźnego
          // sygnału w ogóle (np. bardzo łagodny rozruch) — bezpieczny
          // domyślny wybór to dodatnie, zgodnie z konwencją już
          // ugruntowaną w MotionDetectionService (value >= sensitivity).
          _forwardSign = _signCalibrationSum < 0 ? -1.0 : 1.0;
        }

        final lastSampleAt = _lastSampleAt;
        _lastSampleAt = now;
        if (lastSampleAt == null) return; // brak dt dla pierwszej próbki

        if (value.abs() < _noiseDeadband) return;
        final dtSeconds = now.difference(lastSampleAt).inMicroseconds / 1e6;
        _velocityMps = (_velocityMps + _forwardSign! * value * dtSeconds).clamp(
          0,
          _maxPlausibleMps,
        );
        velocityMps.value = _velocityMps;
        _distanceMeters += _velocityMps * dtSeconds;
        distanceMeters.value = _distanceMeters;
      },
      onError: (_) {
        // Nie ma nawet surowego akcelerometru (desktop) — po prostu nic nie rób.
        stop();
      },
      cancelOnError: true,
    );
  }

  /// Skład NIE stoi w miejscu w chwili potwierdzenia odjazdu — zanim
  /// maszynista zdąży dotknąć "Potwierdź odjazd", skład już jedzie
  /// (zaobserwowane w praktyce: ok. 7-10 km/h). Zerowanie prędkości od
  /// zera w tym momencie zostawiało trwały niedobór do końca odcinka
  /// (np. rzeczywiste 60 km/h pokazywało się jako 20-30 km/h) — stąd
  /// [_typicalSpeedAtConfirmMps] jako punkt startowy zamiast 0.
  static const double _typicalSpeedAtConfirmMps = 2.36; // ~8,5 km/h

  /// Woła ekran wywołujący w chwili, gdy pociąg PRZED CHWILĄ ruszył ze
  /// stacji (patrz [_typicalSpeedAtConfirmMps]) — jedyny sposób trzymania
  /// dryfu w ryzach bez GPS/koła jako korekty. CELOWO nie zeruje
  /// [_biasEstimate] — to osobny, wolno aktualizowany szacunek przesunięcia
  /// zera czujnika (montaż telefonu), nie prędkości; wyzerowanie go razem z
  /// prędkością zgubiłoby dopiero co nauczoną korektę tuż przed kolejnym
  /// ruszeniem, kiedy jest najbardziej aktualna. [_forwardSign] za to
  /// CELOWO jest zerowany — moment tuż po odjeździe to właśnie ta jedna
  /// pewna chwila przyspieszania, z której najlepiej go na nowo
  /// potwierdzić/wyznaczyć (patrz doc-comment [_forwardSign]).
  void resetVelocity() {
    _velocityMps = _typicalSpeedAtConfirmMps;
    velocityMps.value = _velocityMps;
    _distanceMeters = 0;
    distanceMeters.value = 0;
    _lastClearMotionAt = null;
    _forwardSign = null;
    _signCalibrationStartedAt = DateTime.now();
    _signCalibrationSum = 0;
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    _lastSampleAt = null;
  }

  void dispose() {
    stop();
    velocityMps.dispose();
    distanceMeters.dispose();
  }
}
