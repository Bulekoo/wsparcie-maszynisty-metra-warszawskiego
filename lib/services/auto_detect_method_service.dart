import 'package:shared_preferences/shared_preferences.dart';

/// Którą metodą urządzenie próbuje auto-wykrywać odjazd — tylko jedna naraz
/// (obie sterują tym samym callbackiem onDepartureDetected, więc uruchamianie
/// obu równolegle podwajałoby wykrycia). [ble] ma sens tylko natywnie.
enum AutoDetectMethod { accelerometer, ble }

/// Lokalne (per-urządzenie) ustawienie wyboru metody — tak samo jak reszta
/// ustawień auto-wykrywania w MotionSettingsService, celowo bez synchronizacji
/// przez Firestore.
class AutoDetectMethodService {
  static const _methodKey = 'auto_detect_method';
  static const AutoDetectMethod defaultMethod = AutoDetectMethod.accelerometer;

  Future<AutoDetectMethod> getMethod() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(_methodKey);
    return AutoDetectMethod.values.firstWhere(
      (m) => m.name == name,
      orElse: () => defaultMethod,
    );
  }

  Future<void> setMethod(AutoDetectMethod method) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_methodKey, method.name);
  }
}
