import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/services/beacon_detection_service.dart';

void main() {
  test('błąd startScan (wyłączony Bluetooth) zwija nasłuch i leci do wywołującego', () async {
    // Regresja: FlutterBluePlus.startScan rzuca przy wyłączonym adapterze /
    // braku uprawnień. Dawniej `_sub` był już ustawiony, wyjątek ginął w
    // nieawaitowanym wywołaniu, a isActive zostawało true — UI pokazywało
    // "Nasłuchuję…" przy nasłuchu bez skanu.
    final scanResults = StreamController<List<ScanResult>>.broadcast();
    final service = BeaconDetectionService(
      scanResults: () => scanResults.stream,
      startScan: () async => throw Exception('bluetooth must be turned on'),
    );

    await expectLater(
      service.start(matchIdentifier: 'msd:004c:0215', onDepartureDetected: () {}),
      throwsException,
    );
    expect(service.isActive, isFalse);
    expect(scanResults.hasListener, isFalse);

    await scanResults.close();
  });

  test('po nieudanym starcie kolejny start (np. po włączeniu Bluetooth) działa normalnie', () async {
    // Dawniej `_sub != null` po błędzie blokowało każdy kolejny start() aż
    // do stop() — stan nie naprawiał się sam.
    final scanResults = StreamController<List<ScanResult>>.broadcast();
    var attempts = 0;
    final service = BeaconDetectionService(
      scanResults: () => scanResults.stream,
      startScan: () async {
        attempts++;
        if (attempts == 1) throw Exception('bluetooth must be turned on');
      },
    );

    await expectLater(
      service.start(matchIdentifier: 'msd:004c:0215', onDepartureDetected: () {}),
      throwsException,
    );
    await service.start(matchIdentifier: 'msd:004c:0215', onDepartureDetected: () {});

    expect(service.isActive, isTrue);
    expect(scanResults.hasListener, isTrue);

    service.stop();
    expect(service.isActive, isFalse);
    await scanResults.close();
  });
}
