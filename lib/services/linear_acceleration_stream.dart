import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sensors_plus/sensors_plus.dart';

import 'device_sensors_service.dart';

/// Filtr grawitacji dla surowego akcelerometru — czysta logika, do testów.
///
/// `TYPE_LINEAR_ACCELERATION` (sensors_plus: `userAccelerometerEventStream`)
/// to na Androidzie czujnik WIRTUALNY, składany z akcelerometru i żyroskopu.
/// Urządzenie bez żyroskopu (Galaxy Tab A, sporo budżetowych telefonów)
/// tego czujnika nie ma albo ma jego niepewne przybliżenie od producenta —
/// patrz [DeviceSensorInventory.prefersRawAccelerometer]. Surowy
/// akcelerometr ma każde urządzenie; po odjęciu wolno zmiennej składowej
/// (grawitacja, nachylenie uchwytu) zostaje przyspieszenie liniowe, którego
/// używamy do wykrywania ruszenia i hamowania.
///
/// STAŁA CZASOWA, nie stały współczynnik na próbkę. Wcześniej był tu
/// alpha 0.8 z przykładu w dokumentacji Androida (SensorEvent, "isolating
/// the force of gravity") — tam chodzi o potrząśnięcia, a przy 20 ms
/// próbkowania daje to stałą czasową 80 ms: ruszenie składu (1 m/s² przez
/// 15–20 s) „wsiąkało" w grawitację w ~0,2 s, więc odczyt nigdy nie
/// utrzymał się nad progiem przez wymagane 0,4 s
/// (MotionDetectionService.defaultMinSustainedMotion) i tryb zastępczy nie
/// wykrył ani jednego odjazdu (symulacja: 0 na 96). Tablet w uchwycie w
/// kabinie się nie obraca, więc grawitacja w jego układzie jest stała, a
/// średnie przyspieszenie na odcinku stacja–stacja wynosi zero (pociąg
/// stoi na początku i na końcu) — długa stała czasowa zbiega więc do
/// prawdziwej grawitacji, a ruszenie przepuszcza niemal w całości
/// (po 0,4 s zostaje 99 %). [defaultTimeConstant] dobrany symulacją
/// przejazdów (postoje 12–35 s, odcinki 5–150 s, spadki ±3 %): krótsza
/// (15–20 s) dawała fałszywe wykrycia po hamowaniu, dłuższa (60–90 s) nie
/// poprawiała już wykrywalności, a dłużej dochodzi do równowagi po
/// przestawieniu uchwytu.
///
/// Współczynnik liczony z faktycznego odstępu między próbkami ([apply]
/// `dt`) — sensors_plus ma jeden okres próbkowania na czujnik dla całej
/// aplikacji (wygrywa ostatnie wywołanie, np. nagrywanie służby na 200 ms),
/// a system i tak traktuje go tylko jako wskazówkę.
class GravityFilter {
  /// [seed] — znana już grawitacja (patrz [linearAccelerationStream]:
  /// przenoszona między kolejnymi nasłuchami); bez niej pierwsza próbka.
  GravityFilter({this.timeConstant = defaultTimeConstant, ({double x, double y, double z})? seed})
      : _gx = seed?.x,
        _gy = seed?.y,
        _gz = seed?.z;

  static const Duration defaultTimeConstant = Duration(seconds: 45);

  final Duration timeConstant;
  double? _gx, _gy, _gz;

  /// Bieżące oszacowanie grawitacji; null przed pierwszą próbką.
  ({double x, double y, double z})? get gravity =>
      _gx == null ? null : (x: _gx!, y: _gy!, z: _gz!);

  ({double x, double y, double z}) apply(
    double x,
    double y,
    double z, {
    Duration dt = const Duration(milliseconds: 20),
  }) {
    if (_gx == null) {
      // Pierwsza próbka to w całości "grawitacja" — inaczej początek
      // strumienia wyglądałby jak potężne szarpnięcie (−9,81 m/s² skoku).
      _gx = x;
      _gy = y;
      _gz = z;
      return (x: 0, y: 0, z: 0);
    }
    final tau = timeConstant.inMicroseconds / 1e6;
    final step = dt.inMicroseconds / 1e6;
    final alpha = step <= 0 ? 1.0 : tau / (tau + step);
    _gx = alpha * _gx! + (1 - alpha) * x;
    _gy = alpha * _gy! + (1 - alpha) * y;
    _gz = alpha * _gz! + (1 - alpha) * z;
    return (x: x - _gx!, y: y - _gy!, z: z - _gz!);
  }
}

typedef UserAccelerometerSource = Stream<UserAccelerometerEvent> Function(Duration samplingPeriod);
typedef RawAccelerometerSource = Stream<AccelerometerEvent> Function(Duration samplingPeriod);

/// Czy od razu iść w surowy akcelerometr. Może odpowiedzieć synchronicznie
/// (testy) albo przez Future (spis czujników z kanału natywnego).
typedef RawAccelerometerPreference = FutureOr<bool> Function();

Stream<UserAccelerometerEvent> _defaultUserSource(Duration p) => userAccelerometerEventStream(samplingPeriod: p);
Stream<AccelerometerEvent> _defaultRawSource(Duration p) => accelerometerEventStream(samplingPeriod: p);
Future<bool> _defaultPreferRaw() async =>
    (await DeviceSensorsService.inventory())?.prefersRawAccelerometer ?? false;

/// Ostatnia grawitacja z dowolnego nasłuchu w trybie zastępczym. Zegar
/// punktualności zwija i otwiera nasłuch od nowa przy każdym potwierdzonym
/// odjeździe — czyli w trakcie rozpędzania. Świeży filtr wziąłby wtedy
/// pierwszą próbkę (grawitacja + ~1 m/s² ruszenia) za grawitację i przez
/// kolejne minuty widział fałszywe „hamowanie"; na następnej stacji odczyt
/// nie mieścił się w paśmie ciszy, detektor uzbrajał się za późno i gubił
/// odjazd (symulacja przy progu 0,6: 127/160 zamiast 152/160). Uchwyt się
/// nie obraca, więc grawitacja sprzed chwili jest lepsza niż pierwsza
/// próbka. [_sharedGravityMaxAge] — po dłuższej przerwie (koniec służby,
/// przestawiony tablet) zaczynamy od nowa.
({double x, double y, double z})? _sharedGravity;
DateTime? _sharedGravityAt;
const _sharedGravityMaxAge = Duration(minutes: 2);

({double x, double y, double z})? _freshSharedGravity() {
  final at = _sharedGravityAt;
  if (_sharedGravity == null || at == null) return null;
  if (DateTime.now().difference(at) > _sharedGravityMaxAge) return null;
  return _sharedGravity;
}

@visibleForTesting
void resetSharedGravityForTest() {
  _sharedGravity = null;
  _sharedGravityAt = null;
}

/// Odstęp między próbkami do [GravityFilter]: ze znaczników czasu zdarzeń,
/// a gdy te są niewiarygodne (pierwsza próbka, równe/cofnięte znaczniki,
/// dziura po powrocie z tła) — nominalny okres próbkowania.
Duration _sampleStep(DateTime? previous, DateTime current, Duration nominal) {
  final fallback = nominal > Duration.zero ? nominal : const Duration(milliseconds: 20);
  if (previous == null) return fallback;
  final d = current.difference(previous);
  if (d <= Duration.zero || d > const Duration(seconds: 1)) return fallback;
  return d;
}

/// Przyspieszenie liniowe: właściwy czujnik albo — gdy urządzenie nie ma
/// żyroskopu ([preferRaw], patrz
/// [DeviceSensorInventory.prefersRawAccelerometer]) lub gdy właściwy
/// czujnik odmówi (NO_SENSOR, dowolny inny błąd platformy) — surowy
/// akcelerometr przez [GravityFilter]. [onFallback] woła się raz, w chwili
/// wyboru trybu zastępczego, żeby UI mogło powiedzieć maszyniście, że
/// działa tryb zastępczy. Błąd także surowego akcelerometru idzie do
/// słuchacza — wtedy czujników naprawdę nie ma.
Stream<UserAccelerometerEvent> linearAccelerationStream({
  required Duration samplingPeriod,
  void Function()? onFallback,
  UserAccelerometerSource userSource = _defaultUserSource,
  RawAccelerometerSource rawSource = _defaultRawSource,
  RawAccelerometerPreference preferRaw = _defaultPreferRaw,
}) {
  late StreamController<UserAccelerometerEvent> controller;
  StreamSubscription<dynamic>? sub;
  var fellBack = false;
  var cancelled = false;

  void listenRaw() {
    final filter = GravityFilter(seed: _freshSharedGravity());
    DateTime? previous;
    sub = rawSource(samplingPeriod).listen(
      (e) {
        final dt = _sampleStep(previous, e.timestamp, samplingPeriod);
        previous = e.timestamp;
        final lin = filter.apply(e.x, e.y, e.z, dt: dt);
        _sharedGravity = filter.gravity;
        _sharedGravityAt = DateTime.now();
        controller.add(UserAccelerometerEvent(lin.x, lin.y, lin.z, e.timestamp));
      },
      onError: controller.addError,
      onDone: controller.close,
    );
  }

  void fallBack() {
    fellBack = true;
    onFallback?.call();
    listenRaw();
  }

  void listenUser() {
    sub = userSource(samplingPeriod).listen(
      controller.add,
      onError: (Object error, StackTrace stack) {
        if (fellBack) {
          controller.addError(error, stack);
          return;
        }
        sub?.cancel();
        fallBack();
      },
      onDone: () {
        if (!fellBack) controller.close();
      },
      cancelOnError: true,
    );
  }

  void choose(bool raw) {
    if (cancelled) return;
    raw ? fallBack() : listenUser();
  }

  controller = StreamController<UserAccelerometerEvent>(
    onListen: () {
      final FutureOr<bool> preference;
      try {
        preference = preferRaw();
      } catch (_) {
        choose(false);
        return;
      }
      if (preference is Future<bool>) {
        unawaited(preference.then(choose, onError: (Object _) => choose(false)));
      } else {
        choose(preference);
      }
    },
    onCancel: () {
      cancelled = true;
      return sub?.cancel();
    },
  );
  return controller.stream;
}
