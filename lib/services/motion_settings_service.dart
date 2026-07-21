import 'package:shared_preferences/shared_preferences.dart';

/// Lokalne (per-urządzenie) ustawienia eksperymentalnego auto-wykrywania
/// odjazdu. Celowo nie synchronizujemy tego przez Firestore — to ustawienie
/// do testowania na konkretnym telefonie administratora, nie globalna flaga.
class MotionSettingsService {
  static const _enabledKey = 'auto_detect_enabled';
  static const _sensitivityKey = 'auto_detect_sensitivity';

  static const double minSensitivity = 0.5;
  static const double maxSensitivity = 4.0;
  static const double defaultSensitivity = 1.5;

  Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_enabledKey) ?? false;
  }

  Future<void> setEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, value);
  }

  Future<double> getSensitivity() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getDouble(_sensitivityKey) ?? defaultSensitivity;
    return value.clamp(minSensitivity, maxSensitivity);
  }

  Future<void> setSensitivity(double value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_sensitivityKey, value.clamp(minSensitivity, maxSensitivity));
  }
}
