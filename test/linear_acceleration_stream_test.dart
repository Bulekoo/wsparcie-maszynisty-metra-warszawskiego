import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/services/linear_acceleration_stream.dart';
import 'package:sensors_plus/sensors_plus.dart';

void main() {
  group('GravityFilter', () {
    test('pierwsza próbka jest w całości grawitacją — zero, nie szarpnięcie', () {
      final f = GravityFilter();
      final r = f.apply(0, 0, 9.81);
      expect(r.x, 0);
      expect(r.y, 0);
      expect(r.z, 0);
    });

    test('stała grawitacja po ustaleniu daje przyspieszenie liniowe ~0', () {
      final f = GravityFilter();
      ({double x, double y, double z}) last = (x: 1, y: 1, z: 1);
      for (var i = 0; i < 50; i++) {
        last = f.apply(0.3, -0.2, 9.81);
      }
      expect(last.x.abs(), lessThan(1e-6));
      expect(last.y.abs(), lessThan(1e-6));
      expect(last.z.abs(), lessThan(1e-6));
    });

    test('skok przyspieszenia (ruszenie) przechodzi przez filtr niemal w całości', () {
      final f = GravityFilter();
      for (var i = 0; i < 50; i++) {
        f.apply(0, 0, 9.81);
      }
      // ruszenie: +1,5 m/s² wzdłuż osi x
      final r = f.apply(1.5, 0, 9.81);
      // alpha 0.8 → pierwsza próbka skoku zachowuje 80 % wartości
      expect(r.x, closeTo(1.2, 1e-9));
      expect(r.z.abs(), lessThan(1e-6));
    });
  });

  group('linearAccelerationStream', () {
    UserAccelerometerEvent user(double x) => UserAccelerometerEvent(x, 0, 0, DateTime(2026));
    AccelerometerEvent raw(double x, double z) => AccelerometerEvent(x, 0, z, DateTime(2026));

    test('właściwy czujnik działa — brak przełączenia, zdarzenia lecą bez zmian', () async {
      final userCtl = StreamController<UserAccelerometerEvent>();
      var fallbacks = 0;
      final stream = linearAccelerationStream(
        samplingPeriod: const Duration(milliseconds: 20),
        onFallback: () => fallbacks++,
        userSource: (_) => userCtl.stream,
        rawSource: (_) => fail('surowy akcelerometr nie powinien być użyty'),
      );
      final got = <double>[];
      final sub = stream.listen((e) => got.add(e.x));
      userCtl.add(user(0.5));
      userCtl.add(user(-0.5));
      await Future<void>.delayed(Duration.zero);
      expect(got, [0.5, -0.5]);
      expect(fallbacks, 0);
      await sub.cancel();
      await userCtl.close();
    });

    test('NO_SENSOR z właściwego czujnika → raz onFallback i odczyty z surowego po filtrze', () async {
      final userCtl = StreamController<UserAccelerometerEvent>();
      final rawCtl = StreamController<AccelerometerEvent>();
      var fallbacks = 0;
      final stream = linearAccelerationStream(
        samplingPeriod: const Duration(milliseconds: 20),
        onFallback: () => fallbacks++,
        userSource: (_) => userCtl.stream,
        rawSource: (_) => rawCtl.stream,
      );
      final got = <UserAccelerometerEvent>[];
      final errors = <Object>[];
      final sub = stream.listen(got.add, onError: errors.add);
      // tak zgłasza to sensors_plus na Androidzie bez żyroskopu
      userCtl.addError(StateError('NO_SENSOR: Sensor not found'));
      await Future<void>.delayed(Duration.zero);
      expect(fallbacks, 1);
      expect(errors, isEmpty, reason: 'błąd właściwego czujnika nie może dotrzeć do słuchacza');
      rawCtl.add(raw(0, 9.81)); // pierwsza = grawitacja → 0
      rawCtl.add(raw(2.0, 9.81)); // ruszenie
      await Future<void>.delayed(Duration.zero);
      expect(got, hasLength(2));
      expect(got[0].x, 0);
      expect(got[0].z, 0);
      expect(got[1].x, closeTo(1.6, 1e-9));
      expect(got[1].z.abs(), lessThan(1e-6));
      await sub.cancel();
      await userCtl.close();
      await rawCtl.close();
    });

    test('błąd także surowego akcelerometru dociera do słuchacza', () async {
      final userCtl = StreamController<UserAccelerometerEvent>();
      final rawCtl = StreamController<AccelerometerEvent>();
      final stream = linearAccelerationStream(
        samplingPeriod: const Duration(milliseconds: 20),
        userSource: (_) => userCtl.stream,
        rawSource: (_) => rawCtl.stream,
      );
      final errors = <Object>[];
      final sub = stream.listen((_) {}, onError: errors.add);
      userCtl.addError(StateError('NO_SENSOR'));
      await Future<void>.delayed(Duration.zero);
      rawCtl.addError(StateError('NO_SENSOR'));
      await Future<void>.delayed(Duration.zero);
      expect(errors, hasLength(1));
      await sub.cancel();
      await userCtl.close();
      await rawCtl.close();
    });

    test('anulowanie subskrypcji odpina źródło', () async {
      final userCtl = StreamController<UserAccelerometerEvent>(sync: true);
      final stream = linearAccelerationStream(
        samplingPeriod: const Duration(milliseconds: 20),
        userSource: (_) => userCtl.stream,
      );
      final sub = stream.listen((_) {});
      expect(userCtl.hasListener, isTrue);
      await sub.cancel();
      expect(userCtl.hasListener, isFalse);
      await userCtl.close();
    });
  });
}
