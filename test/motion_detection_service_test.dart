import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/services/motion_detection_service.dart';
import 'package:sensors_plus/sensors_plus.dart';

UserAccelerometerEvent _event(double x) => UserAccelerometerEvent(x, 0, 0, DateTime.now());

void main() {
  test('drugi start() wygrywa nad pierwszym — nasłuch przechodzi na nowe parametry/stream', () {
    // Regresja: start() przy istniejącej subskrypcji był no-opem, więc przy
    // dwóch nakładających się _applyAutoDetectMethod detektor zostawał z
    // parametrami POPRZEDNIEGO przystanku, a aktualne wywołanie nic nie
    // robiło.
    final first = StreamController<UserAccelerometerEvent>.broadcast(sync: true);
    final second = StreamController<UserAccelerometerEvent>.broadcast(sync: true);
    var factoryCalls = 0;
    final service = MotionDetectionService(
      streamFactory: (_, {onFallback}) => factoryCalls++ == 0 ? first.stream : second.stream,
    );
    var detectedByFirst = 0;
    var detectedBySecond = 0;

    service.start(
      sensitivity: 0.5,
      quietPeriod: Duration.zero,
      minSustainedMotion: Duration.zero,
      onDepartureDetected: () => detectedByFirst++,
    );
    service.start(
      sensitivity: 0.5,
      quietPeriod: Duration.zero,
      minSustainedMotion: Duration.zero,
      onDepartureDetected: () => detectedBySecond++,
    );

    expect(first.hasListener, isFalse, reason: 'stara subskrypcja musi zostać zwinięta');
    expect(second.hasListener, isTrue);

    // Cisza (uzbrojenie przy zerowym quietPeriod), potem ruch powyżej progu.
    second.add(_event(0));
    second.add(_event(1.0));

    expect(detectedBySecond, 1);
    expect(detectedByFirst, 0);

    service.dispose();
    first.close();
    second.close();
  });

  test('martwy strumień czujnika (web): watchdog zwija nasłuch i zgłasza onUnavailable', () async {
    // Regresja: na web strumień nigdy nie zgłasza błędu — w Safari daje
    // dokładnie jedną zerową próbkę i milknie. Dawniej isActive zostawało
    // true (zielona ikona), a odjazd nigdy nie był wykrywany.
    final stream = StreamController<UserAccelerometerEvent>.broadcast(sync: true);
    final service = MotionDetectionService(streamFactory: (_, {onFallback}) => stream.stream);
    var unavailable = 0;

    service.start(
      sensitivity: 0.5,
      onDepartureDetected: () {},
      onUnavailable: () => unavailable++,
      watchdogTimeout: const Duration(milliseconds: 50),
    );
    stream.add(_event(0)); // jedyna próbka, jaką daje Safari
    expect(service.isActive, isTrue);

    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(unavailable, 1);
    expect(service.isActive, isFalse);
    expect(stream.hasListener, isFalse);

    await stream.close();
  });

  test('żywy czujnik: watchdog niczego nie zwija', () async {
    final stream = StreamController<UserAccelerometerEvent>.broadcast(sync: true);
    final service = MotionDetectionService(streamFactory: (_, {onFallback}) => stream.stream);
    var unavailable = 0;

    service.start(
      sensitivity: 0.5,
      onDepartureDetected: () {},
      onUnavailable: () => unavailable++,
      watchdogTimeout: const Duration(milliseconds: 50),
    );
    for (var i = 0; i < MotionDetectionService.watchdogMinSamples; i++) {
      stream.add(_event(0.01));
    }

    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(unavailable, 0);
    expect(service.isActive, isTrue);

    service.dispose();
    await stream.close();
  });

  test('stop() przed upływem watchdoga nie zgłasza onUnavailable', () async {
    final stream = StreamController<UserAccelerometerEvent>.broadcast(sync: true);
    final service = MotionDetectionService(streamFactory: (_, {onFallback}) => stream.stream);
    var unavailable = 0;

    service.start(
      sensitivity: 0.5,
      onDepartureDetected: () {},
      onUnavailable: () => unavailable++,
      watchdogTimeout: const Duration(milliseconds: 50),
    );
    service.stop();

    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(unavailable, 0);
    await stream.close();
  });
}
