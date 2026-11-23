import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Stałe `android.hardware.Sensor.TYPE_*` — tylko te, o które aplikacja
/// pyta albo które pokazuje na ekranie „Czujniki urządzenia".
abstract final class AndroidSensorType {
  static const accelerometer = 1;
  static const magneticField = 2;
  static const gyroscope = 4;
  static const light = 5;
  static const pressure = 6;
  static const proximity = 8;
  static const gravity = 9;
  static const linearAcceleration = 10;
  static const rotationVector = 11;
  static const gameRotationVector = 15;
}

// Odpowiedź kanału jest nasza, ale to tylko diagnostyka — zły typ pola ma
// dać pustą wartość, nie wyjątek.
int? _int(Object? v) => v is num ? v.toInt() : null;
double? _double(Object? v) => v is num ? v.toDouble() : null;
String? _string(Object? v) => v is String ? v : null;

/// Jeden czujnik z `SensorManager.getSensorList(TYPE_ALL)`.
class DeviceSensorInfo {
  const DeviceSensorInfo({
    required this.type,
    required this.stringType,
    required this.name,
    required this.vendor,
    this.version,
    this.minDelayUs,
    this.maxRange,
    this.resolution,
    this.isWakeUp = false,
  });

  final int type;
  final String stringType;
  final String name;
  final String vendor;
  final int? version;

  /// Najkrótszy odstęp między próbkami w µs; 0 = czujnik „na zmianę"
  /// (nie strumieniowy).
  final int? minDelayUs;
  final double? maxRange;
  final double? resolution;
  final bool isWakeUp;

  factory DeviceSensorInfo.fromMap(Map<Object?, Object?> m) => DeviceSensorInfo(
        type: _int(m['type']) ?? -1,
        stringType: _string(m['stringType']) ?? '',
        name: _string(m['name']) ?? '',
        vendor: _string(m['vendor']) ?? '',
        version: _int(m['version']),
        minDelayUs: _int(m['minDelayUs']),
        maxRange: _double(m['maxRange']),
        resolution: _double(m['resolution']),
        isWakeUp: m['isWakeUp'] == true,
      );
}

/// Co Android faktycznie udostępnia aplikacji. Źródło: kanał
/// `maszynista_metra/device_sensors` w MainActivity.kt.
class DeviceSensorInventory {
  const DeviceSensorInventory({
    required this.sensors,
    required this.defaultTypes,
    this.manufacturer,
    this.model,
    this.androidRelease,
    this.sdkInt,
  });

  final List<DeviceSensorInfo> sensors;

  /// Typy, dla których `getDefaultSensor(typ)` zwraca czujnik — dokładnie
  /// to sprawdza sensors_plus, zanim zgłosi NO_SENSOR.
  final Set<int> defaultTypes;
  final String? manufacturer;
  final String? model;
  final String? androidRelease;
  final int? sdkInt;

  bool has(int type) => defaultTypes.contains(type);

  bool get hasAccelerometer => has(AndroidSensorType.accelerometer);
  bool get hasGyroscope => has(AndroidSensorType.gyroscope);
  bool get hasLinearAcceleration => has(AndroidSensorType.linearAcceleration);
  bool get hasMagnetometer => has(AndroidSensorType.magneticField);

  /// Czy przyspieszenie liniowe brać od razu z surowego akcelerometru
  /// (patrz linearAccelerationStream), zamiast z TYPE_LINEAR_ACCELERATION.
  ///
  /// Android (AOSP) składa TYPE_LINEAR_ACCELERATION z akcelerometru i
  /// ŻYROSKOPU. Bez żyroskopu (Galaxy Tab A i inne budżetowe tablety) albo
  /// czujnika nie ma wcale (sensors_plus: NO_SENSOR — to już obsługiwał
  /// tryb zastępczy), albo dokłada go producent jako własne przybliżenie,
  /// o którym nic nie wiemy — potrafi milczeć albo podawać same zera, a
  /// wtedy nie ma błędu, na który mógłby zareagować tryb zastępczy, i
  /// auto-wykrywanie po cichu nic nie widzi. Bez żyroskopu bierzemy więc
  /// zawsze surowy akcelerometr przez nasz filtr grawitacji — zachowanie
  /// przewidywalne i takie samo na każdym takim urządzeniu.
  bool get prefersRawAccelerometer =>
      hasAccelerometer && (!hasGyroscope || !hasLinearAcceleration);

  String get deviceLabel {
    final parts = [
      if (manufacturer != null && manufacturer!.isNotEmpty) manufacturer!,
      if (model != null && model!.isNotEmpty) model!,
    ];
    return parts.isEmpty ? 'Nieznane urządzenie' : parts.join(' ');
  }

  factory DeviceSensorInventory.fromMap(Map<Object?, Object?> m) {
    final rawSensors = m['sensors'];
    final rawDefaults = m['defaultTypes'];
    return DeviceSensorInventory(
      manufacturer: _string(m['manufacturer']),
      model: _string(m['model']),
      androidRelease: _string(m['androidRelease']),
      sdkInt: _int(m['sdkInt']),
      sensors: rawSensors is List
          ? [
              for (final s in rawSensors)
                if (s is Map) DeviceSensorInfo.fromMap(s),
            ]
          : const [],
      defaultTypes: rawDefaults is List
          ? {
              for (final t in rawDefaults)
                if (t is num) t.toInt(),
            }
          : const {},
    );
  }
}

/// Spis czujników urządzenia — tylko natywny Android. Wynik jest stały przez
/// cały czas życia procesu (czujniki nie pojawiają się w locie), więc
/// liczony raz i trzymany w pamięci.
class DeviceSensorsService {
  DeviceSensorsService._();

  static const _channel = MethodChannel('maszynista_metra/device_sensors');
  static Future<DeviceSensorInventory?>? _cached;

  /// Null poza Androidem (web, iOS, desktop) i gdy kanał nie odpowie —
  /// wywołujący zachowują się wtedy tak jak przed wprowadzeniem spisu.
  static Future<DeviceSensorInventory?> inventory() => _cached ??= _load();

  static Future<DeviceSensorInventory?> _load() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('listSensors');
      if (raw == null) return null;
      return DeviceSensorInventory.fromMap(raw);
    } catch (_) {
      // MissingPluginException (testy, stara wersja natywna), błąd
      // platformy — spis to tylko podpowiedź, nigdy powód do awarii.
      return null;
    }
  }
}
