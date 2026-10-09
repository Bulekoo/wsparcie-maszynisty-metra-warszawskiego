import 'dart:async';

import 'package:sensors_plus/sensors_plus.dart';

/// Filtr grawitacji dla surowego akcelerometru — czysta logika, do testów.
///
/// `TYPE_LINEAR_ACCELERATION` (sensors_plus: `userAccelerometerEventStream`)
/// to na Androidzie czujnik WIRTUALNY, składany z akcelerometru i żyroskopu.
/// Telefon bez żyroskopu (sporo budżetowych modeli) tego czujnika nie ma —
/// sensors_plus zgłasza wtedy błąd NO_SENSOR, a nasz nasłuch po cichu się
/// zwijał: dla maszynisty wyglądało to, jakby aplikacja nie miała uprawnień
/// do czujników. Surowy akcelerometr ma każdy telefon; po odjęciu wolno
/// zmiennej składowej (grawitacja, nachylenie telefonu) zostaje to samo
/// przyspieszenie liniowe, którego używamy do wykrywania ruszenia i
/// hamowania — mniej dokładnie niż z żyroskopem, ale zamiast niczego.
///
/// Współczynnik 0.8 to wartość z dokumentacji Androida (SensorEvent,
/// "isolating the force of gravity") dla SENSOR_DELAY_GAME — tego samego
/// okresu próbkowania, którego używamy.
class GravityFilter {
  GravityFilter({this.alpha = 0.8});

  final double alpha;
  double? _gx, _gy, _gz;

  ({double x, double y, double z}) apply(double x, double y, double z) {
    if (_gx == null) {
      // Pierwsza próbka to w całości "grawitacja" — inaczej początek
      // strumienia wyglądałby jak potężne szarpnięcie (−9,81 m/s² skoku).
      _gx = x;
      _gy = y;
      _gz = z;
      return (x: 0, y: 0, z: 0);
    }
    _gx = alpha * _gx! + (1 - alpha) * x;
    _gy = alpha * _gy! + (1 - alpha) * y;
    _gz = alpha * _gz! + (1 - alpha) * z;
    return (x: x - _gx!, y: y - _gy!, z: z - _gz!);
  }
}

typedef UserAccelerometerSource = Stream<UserAccelerometerEvent> Function(Duration samplingPeriod);
typedef RawAccelerometerSource = Stream<AccelerometerEvent> Function(Duration samplingPeriod);

Stream<UserAccelerometerEvent> _defaultUserSource(Duration p) => userAccelerometerEventStream(samplingPeriod: p);
Stream<AccelerometerEvent> _defaultRawSource(Duration p) => accelerometerEventStream(samplingPeriod: p);

/// Przyspieszenie liniowe: najpierw właściwy czujnik, a gdy ten odmówi
/// (NO_SENSOR na Androidzie bez żyroskopu, dowolny inny błąd platformy) —
/// surowy akcelerometr przez [GravityFilter]. [onFallback] woła się raz, w
/// chwili przełączenia, żeby UI mogło powiedzieć maszyniście, że działa
/// tryb zastępczy. Błąd także surowego akcelerometru idzie do słuchacza —
/// wtedy czujników naprawdę nie ma.
Stream<UserAccelerometerEvent> linearAccelerationStream({
  required Duration samplingPeriod,
  void Function()? onFallback,
  UserAccelerometerSource userSource = _defaultUserSource,
  RawAccelerometerSource rawSource = _defaultRawSource,
}) {
  late StreamController<UserAccelerometerEvent> controller;
  StreamSubscription<dynamic>? sub;
  var fellBack = false;

  void listenRaw() {
    final filter = GravityFilter();
    sub = rawSource(samplingPeriod).listen(
      (e) {
        final lin = filter.apply(e.x, e.y, e.z);
        controller.add(UserAccelerometerEvent(lin.x, lin.y, lin.z, e.timestamp));
      },
      onError: controller.addError,
      onDone: controller.close,
    );
  }

  controller = StreamController<UserAccelerometerEvent>(
    onListen: () {
      sub = userSource(samplingPeriod).listen(
        controller.add,
        onError: (Object error, StackTrace stack) {
          if (fellBack) {
            controller.addError(error, stack);
            return;
          }
          fellBack = true;
          sub?.cancel();
          onFallback?.call();
          listenRaw();
        },
        onDone: () {
          if (!fellBack) controller.close();
        },
        cancelOnError: true,
      );
    },
    onCancel: () => sub?.cancel(),
  );
  return controller.stream;
}
