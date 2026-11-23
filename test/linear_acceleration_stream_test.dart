import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/services/linear_acceleration_stream.dart';
import 'package:sensors_plus/sensors_plus.dart';

void main() {
  group('GravityFilter', () {
    test('znana grawitacja (zalążek) zastępuje pierwszą próbkę', () {
      final f = GravityFilter(seed: (x: 0, y: 0, z: 9.81));
      expect(f.gravity, (x: 0.0, y: 0.0, z: 9.81));
      // nasłuch otwarty w trakcie ruszenia: 1 m/s² widać od razu
      final r = f.apply(1.0, 0, 9.81);
      expect(r.x, closeTo(1.0, 0.01));
    });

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

    test('przestawiony uchwyt (inne nachylenie) — filtr dochodzi do nowej grawitacji', () {
      final f = GravityFilter();
      f.apply(0, 0, 9.81);
      ({double x, double y, double z}) last = (x: 1, y: 1, z: 1);
      // 5 stałych czasowych przy 20 ms
      final n = GravityFilter.defaultTimeConstant.inMilliseconds * 5 ~/ 20;
      for (var i = 0; i < n; i++) {
        last = f.apply(0.3, -0.2, 9.81);
      }
      expect(last.x.abs(), lessThan(0.3 * 0.01));
      expect(last.y.abs(), lessThan(0.2 * 0.01));
    });

    test('utrzymane ruszenie NIE wsiąka w grawitację (regresja: alpha 0.8 zjadał je w 0,2 s)', () {
      final f = GravityFilter();
      for (var i = 0; i < 50; i++) {
        f.apply(0, 0, 9.81);
      }
      // ruszenie: +1,0 m/s² wzdłuż osi x, przez 0,4 s (minSustainedMotion)
      ({double x, double y, double z}) r = (x: 0, y: 0, z: 0);
      for (var i = 0; i < 20; i++) {
        r = f.apply(1.0, 0, 9.81);
      }
      expect(r.x, greaterThan(0.98));
      expect(r.z.abs(), lessThan(1e-6));
      // i nadal wyraźnie po 10 s rozpędzania (próg domyślny 0,4 m/s²)
      for (var i = 0; i < 480; i++) {
        r = f.apply(1.0, 0, 9.81);
      }
      expect(r.x, greaterThan(0.75));
    });

    test('odpowiedź zależy od czasu, nie od liczby próbek (200 ms ≈ 20 ms)', () {
      double after(Duration dt, int samples) {
        final f = GravityFilter();
        f.apply(0, 0, 9.81, dt: dt);
        var x = 0.0;
        for (var i = 0; i < samples; i++) {
          x = f.apply(1.0, 0, 9.81, dt: dt).x;
        }
        return x;
      }

      // 10 s w obu przypadkach
      final fast = after(const Duration(milliseconds: 20), 500);
      final slow = after(const Duration(milliseconds: 200), 50);
      expect(slow, closeTo(fast, 0.01));
    });
  });

  group('linearAccelerationStream', () {
    setUp(resetSharedGravityForTest);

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
        preferRaw: () => false,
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
        preferRaw: () => false,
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
      // długa stała czasowa — skok przechodzi praktycznie w całości
      expect(got[1].x, closeTo(2.0, 0.01));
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
        preferRaw: () => false,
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
        preferRaw: () => false,
      );
      final sub = stream.listen((_) {});
      expect(userCtl.hasListener, isTrue);
      await sub.cancel();
      expect(userCtl.hasListener, isFalse);
      await userCtl.close();
    });

    test('urządzenie bez żyroskopu (spis czujników) → od razu surowy akcelerometr, '
        'właściwego czujnika nie dotykamy', () async {
      final rawCtl = StreamController<AccelerometerEvent>();
      var fallbacks = 0;
      final stream = linearAccelerationStream(
        samplingPeriod: const Duration(milliseconds: 20),
        onFallback: () => fallbacks++,
        // milczący „wirtualny" czujnik producenta — nie wolno na nim czekać
        userSource: (_) => fail('właściwy czujnik nie powinien być użyty'),
        rawSource: (_) => rawCtl.stream,
        preferRaw: () async => true,
      );
      final got = <UserAccelerometerEvent>[];
      final sub = stream.listen(got.add);
      await Future<void>.delayed(Duration.zero);
      expect(fallbacks, 1);
      expect(rawCtl.hasListener, isTrue);
      final t0 = DateTime(2026, 11, 23, 8);
      rawCtl.add(AccelerometerEvent(0, 0, 9.81, t0));
      rawCtl.add(AccelerometerEvent(1.0, 0, 9.81, t0.add(const Duration(milliseconds: 20))));
      await Future<void>.delayed(Duration.zero);
      expect(got, hasLength(2));
      expect(got[1].x, closeTo(1.0, 0.01));
      await sub.cancel();
      expect(rawCtl.hasListener, isFalse);
      await rawCtl.close();
    });

    test('błąd przy odczycie spisu czujników → zwykła ścieżka przez właściwy czujnik', () async {
      final userCtl = StreamController<UserAccelerometerEvent>();
      final stream = linearAccelerationStream(
        samplingPeriod: const Duration(milliseconds: 20),
        userSource: (_) => userCtl.stream,
        rawSource: (_) => fail('surowy akcelerometr nie powinien być użyty'),
        preferRaw: () async => throw StateError('kanał nie odpowiada'),
      );
      final got = <double>[];
      final sub = stream.listen((e) => got.add(e.x));
      await Future<void>.delayed(Duration.zero);
      userCtl.add(user(0.7));
      await Future<void>.delayed(Duration.zero);
      expect(got, [0.7]);
      await sub.cancel();
      await userCtl.close();
    });

    test('ponowne otwarcie nasłuchu w trakcie ruszenia pamięta grawitację z poprzedniego', () async {
      Future<List<double>> listenOnce(List<double> xs) async {
        final rawCtl = StreamController<AccelerometerEvent>();
        final stream = linearAccelerationStream(
          samplingPeriod: const Duration(milliseconds: 20),
          rawSource: (_) => rawCtl.stream,
          preferRaw: () => true,
        );
        final got = <double>[];
        final sub = stream.listen((e) => got.add(e.x));
        final t0 = DateTime(2026, 11, 23, 8);
        for (var i = 0; i < xs.length; i++) {
          rawCtl.add(AccelerometerEvent(xs[i], 0, 9.81, t0.add(Duration(milliseconds: 20 * i))));
        }
        await Future<void>.delayed(Duration.zero);
        await sub.cancel();
        await rawCtl.close();
        return got;
      }

      // postój na stacji
      await listenOnce(List.filled(100, 0.0));
      // potwierdzony odjazd → zegar otwiera nasłuch od nowa, skład już rusza
      final second = await listenOnce(List.filled(20, 1.0));
      expect(second.first, closeTo(1.0, 0.01),
          reason: 'bez pamięci grawitacji pierwsza próbka ruszenia dałaby 0');
      expect(second.last, greaterThan(0.98));
    });

    test('anulowanie przed odpowiedzią spisu czujników — żadne źródło nie zostaje otwarte', () async {
      final preference = Completer<bool>();
      var opened = 0;
      final stream = linearAccelerationStream(
        samplingPeriod: const Duration(milliseconds: 20),
        userSource: (_) {
          opened++;
          return const Stream.empty();
        },
        rawSource: (_) {
          opened++;
          return const Stream.empty();
        },
        preferRaw: () => preference.future,
      );
      final sub = stream.listen((_) {});
      await sub.cancel();
      preference.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(opened, 0);
    });
  });
}
