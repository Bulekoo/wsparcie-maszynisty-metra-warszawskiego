import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/screens/device_sensors_screen.dart';
import 'package:maszynista_metra/services/device_sensors_service.dart';
import 'package:sensors_plus/sensors_plus.dart';

/// Tak (w przybliżeniu) odpowiada kanał natywny na Galaxy Tab A: sam
/// akcelerometr, bez żyroskopu i magnetometru.
Map<Object?, Object?> _galaxyTabAPayload({bool vendorLinearAcceleration = false}) => {
      'manufacturer': 'samsung',
      'model': 'SM-T295',
      'androidRelease': '11',
      'sdkInt': 30,
      'defaultTypes': <Object?>[
        AndroidSensorType.accelerometer,
        AndroidSensorType.light,
        if (vendorLinearAcceleration) AndroidSensorType.linearAcceleration,
      ],
      'sensors': <Object?>[
        {
          'type': AndroidSensorType.accelerometer,
          'stringType': 'android.sensor.accelerometer',
          'name': 'Accelerometer Sensor',
          'vendor': 'STMicroelectronics',
          'version': 1,
          'minDelayUs': 10000,
          'maxRange': 78.4,
          'resolution': 0.0024,
          'isWakeUp': false,
        },
        {
          'type': AndroidSensorType.light,
          'stringType': 'android.sensor.light',
          'name': 'Light Sensor',
          'vendor': 'Capella',
          'isWakeUp': false,
        },
        if (vendorLinearAcceleration)
          {
            'type': AndroidSensorType.linearAcceleration,
            'stringType': 'android.sensor.linear_acceleration',
            'name': 'Linear Acceleration Sensor',
            'vendor': 'Samsung Electronics',
          },
      ],
    };

Map<Object?, Object?> _phonePayload() => {
      'manufacturer': 'Google',
      'model': 'Pixel 8',
      'androidRelease': '15',
      'sdkInt': 35,
      'defaultTypes': <Object?>[
        AndroidSensorType.accelerometer,
        AndroidSensorType.gyroscope,
        AndroidSensorType.magneticField,
        AndroidSensorType.linearAcceleration,
        AndroidSensorType.gravity,
      ],
      'sensors': <Object?>[],
    };

void main() {
  group('DeviceSensorInventory', () {
    test('Galaxy Tab A: sam akcelerometr → tryb zastępczy', () {
      final inv = DeviceSensorInventory.fromMap(_galaxyTabAPayload());
      expect(inv.deviceLabel, 'samsung SM-T295');
      expect(inv.sdkInt, 30);
      expect(inv.sensors, hasLength(2));
      expect(inv.sensors.first.name, 'Accelerometer Sensor');
      expect(inv.sensors.first.maxRange, closeTo(78.4, 1e-9));
      expect(inv.hasAccelerometer, isTrue);
      expect(inv.hasGyroscope, isFalse);
      expect(inv.hasMagnetometer, isFalse);
      expect(inv.hasLinearAcceleration, isFalse);
      expect(inv.prefersRawAccelerometer, isTrue);
    });

    test('przyspieszenie liniowe producenta bez żyroskopu jest pomijane', () {
      final inv = DeviceSensorInventory.fromMap(_galaxyTabAPayload(vendorLinearAcceleration: true));
      expect(inv.hasLinearAcceleration, isTrue);
      expect(inv.hasGyroscope, isFalse);
      expect(inv.prefersRawAccelerometer, isTrue);
    });

    test('telefon z żyroskopem → właściwy czujnik', () {
      final inv = DeviceSensorInventory.fromMap(_phonePayload());
      expect(inv.prefersRawAccelerometer, isFalse);
    });

    test('bez akcelerometru nie ma czego wybierać — nie udajemy trybu zastępczego', () {
      final inv = DeviceSensorInventory.fromMap({'defaultTypes': <Object?>[], 'sensors': <Object?>[]});
      expect(inv.hasAccelerometer, isFalse);
      expect(inv.prefersRawAccelerometer, isFalse);
      expect(inv.deviceLabel, 'Nieznane urządzenie');
    });

    test('uszkodzona odpowiedź kanału nie wywraca parsowania', () {
      final inv = DeviceSensorInventory.fromMap({
        'sdkInt': 'trzydzieści',
        'model': 42,
        'defaultTypes': 'zły typ',
        'sensors': <Object?>['nie mapa', 7],
      });
      expect(inv.sensors, isEmpty);
      expect(inv.defaultTypes, isEmpty);
      expect(inv.sdkInt, isNull);
      expect(inv.deviceLabel, 'Nieznane urządzenie');
    });
  });

  group('DeviceSensorsScreen', () {
    testWidgets('Galaxy Tab A: pokazuje brak żyroskopu i tryb zastępczy', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeviceSensorsScreen(
            loadInventory: () async => DeviceSensorInventory.fromMap(_galaxyTabAPayload()),
            liveStream: ({onFallback}) => const Stream.empty(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('samsung SM-T295'), findsOneWidget);
      expect(find.textContaining('trybie zastępczym'), findsOneWidget);
      expect(find.text('Żyroskop'), findsOneWidget);
      expect(find.text('bez niego działa tryb zastępczy'), findsOneWidget);
    });

    testWidgets('test odczytów: próbki z trybu zastępczego są liczone i opisane', (tester) async {
      // pełna lista czujników + test na jednym ekranie (jak na tablecie)
      await tester.binding.setSurfaceSize(const Size(800, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final ctl = StreamController<UserAccelerometerEvent>.broadcast();
      await tester.pumpWidget(
        MaterialApp(
          home: DeviceSensorsScreen(
            loadInventory: () async => DeviceSensorInventory.fromMap(_galaxyTabAPayload()),
            liveStream: ({onFallback}) {
              scheduleMicrotask(() => onFallback?.call());
              return ctl.stream;
            },
            testDuration: const Duration(seconds: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sprawdź odczyty'));
      await tester.pump();
      for (var i = 0; i < 5; i++) {
        ctl.add(UserAccelerometerEvent(0.1 * i, 0, 0, DateTime(2026)));
      }
      await tester.pump();
      expect(find.text('Odebrane próbki: 5'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('Czujnik działa: 5 próbek'), findsOneWidget);
      expect(find.textContaining('tryb zastępczy'), findsWidgets);
      await ctl.close();
    });

    testWidgets('test odczytów: cisza ze strumienia → jasny komunikat, że czujnik nie odpowiada',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeviceSensorsScreen(
            loadInventory: () async => null,
            liveStream: ({onFallback}) => const Stream.empty(),
            testDuration: const Duration(seconds: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sprawdź odczyty'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('czujnik nie odpowiada'), findsOneWidget);
    });

    testWidgets('test odczytów: błąd czujnika jest pokazany', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeviceSensorsScreen(
            loadInventory: () async => null,
            liveStream: ({onFallback}) => Stream.error(StateError('NO_SENSOR')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sprawdź odczyty'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Błąd czujnika'), findsOneWidget);
    });
  });
}
