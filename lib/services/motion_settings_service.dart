import 'package:shared_preferences/shared_preferences.dart';

/// Oś telefonu brana pod uwagę przy wykrywaniu odjazdu. [magnitude] (domyślna)
/// reaguje na ruch w dowolnym kierunku — prostsze w konfiguracji, ale bardziej
/// podatne na fałszywe potwierdzenia (szarpnięcia, wibracje). Wybranie
/// konkretnej osi ma sens tylko wtedy, gdy telefon jest zawsze montowany w
/// kabinie w tej samej, znanej orientacji, zgodnej z kierunkiem jazdy.
enum MotionAxis { magnitude, x, y, z }

extension MotionAxisLabel on MotionAxis {
  String get label {
    switch (this) {
      case MotionAxis.magnitude:
        return 'Dowolny kierunek (suma wszystkich osi) — mniej dokładny';
      case MotionAxis.x:
        return 'Oś X (lewo-prawo telefonu)';
      case MotionAxis.y:
        return 'Oś Y (góra-dół telefonu)';
      case MotionAxis.z:
        return 'Oś Z (przód-tył, prostopadle do ekranu)';
    }
  }
}

/// Lokalne (per-urządzenie) ustawienia eksperymentalnego auto-wykrywania
/// odjazdu. Celowo nie synchronizujemy tego przez Firestore — to ustawienie
/// do testowania na konkretnym telefonie, nie globalna flaga.
class MotionSettingsService {
  static const _enabledKey = 'auto_detect_enabled';
  static const _sensitivityKey = 'auto_detect_sensitivity';
  static const _axisKey = 'auto_detect_axis';
  static const _axisInvertedKey = 'auto_detect_axis_inverted';
  static const _quietToleranceKey = 'auto_detect_quiet_tolerance';
  static const _quietDurationSecondsKey = 'auto_detect_quiet_duration_seconds';
  static const _minArmDelayFractionKey = 'auto_detect_min_arm_delay_fraction';
  static const _minSustainedMotionSecondsKey =
      'auto_detect_min_sustained_motion_seconds';

  static const double minSensitivity = 0.0;
  static const double maxSensitivity = 1.5;
  static const double defaultSensitivity = 0.4;
  static const MotionAxis defaultAxis = MotionAxis.magnitude;

  /// Tolerancja "bezruchu" (patrz MotionDetectionService) — próbka liczy się
  /// jako postój tylko gdy jej wartość bezwzględna mieści się w tym paśmie
  /// wokół zera. Musi być pasmem, nie samym progiem czułości odjazdu — czujnik
  /// nigdy nie pokaże dokładnie 0, a przy okazji twarde hamowanie daje DUŻĄ
  /// wartość ZE ZNAKIEM PRZECIWNYM do ruszania, więc porównanie tylko
  /// "< czułość" (bez wartości bezwzględnej) błędnie liczyło szarpnięcie przy
  /// hamowaniu jako postój.
  static const double minQuietTolerance = 0.0;
  static const double maxQuietTolerance = 0.5;
  static const double defaultQuietTolerance = 0.10;

  /// Ile sekund nieprzerwanego bezruchu (w paśmie [quietTolerance]) wymagane
  /// jest, zanim kolejny ciąg próbek nad progiem czułości w ogóle może się
  /// liczyć do wykrycia odjazdu — patrz MotionDetectionService.defaultQuietPeriod.
  static const double minQuietDurationSeconds = 1.0;
  static const double maxQuietDurationSeconds = 5.0;
  static const double defaultQuietDurationSeconds = 2.5;

  /// Jaka część oczekiwanego czasu przejazdu szlaku (patrz SzlakTravelTimeService,
  /// _resolveCooldown w punctuality_clock_screen.dart) musi minąć od
  /// poprzedniego odjazdu, zanim wykrywanie w ogóle MOŻE się uzbroić — chroni
  /// przed nieplanowanym postojem tuż w tunelu (np. sygnałowym) tuż po
  /// odjeździe, fizycznie zbyt wcześnie na dotarcie do kolejnej stacji. Nie
  /// chroni przed postojem bliżej/po oczekiwanym czasie — tego nie da się
  /// odróżnić od prawdziwego przyjazdu bez pozycji GPS, niedostępnej pod
  /// ziemią.
  static const double minMinArmDelayFraction = 0.0;
  static const double maxMinArmDelayFraction = 0.8;
  static const double defaultMinArmDelayFraction = 0.4;

  /// Ile sekund odczyty muszą NIEPRZERWANIE utrzymywać się powyżej progu
  /// czułości, zanim to w ogóle liczy się jako potencjalny odjazd — patrz
  /// MotionDetectionService.defaultMinSustainedMotion. Odróżnia krótki
  /// mechaniczny wstrząs (np. zamknięcie drzwi w Alstomach) od prawdziwego,
  /// utrzymującego się przyspieszania składu.
  static const double minMinSustainedMotionSeconds = 0.1;
  static const double maxMinSustainedMotionSeconds = 1.5;
  static const double defaultMinSustainedMotionSeconds = 0.4;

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

  Future<MotionAxis> getAxis() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(_axisKey);
    return MotionAxis.values.firstWhere((a) => a.name == name, orElse: () => defaultAxis);
  }

  Future<void> setAxis(MotionAxis axis) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_axisKey, axis.name);
  }

  /// Czy próbkę na wybranej osi trzeba odwrócić znak, żeby "do przodu"
  /// (ruszenie) było zawsze dodatnie — zależy od sposobu zamontowania
  /// telefonu w kabinie, ustawiane automatycznie przez kalibrację
  /// (patrz MotionCalibrationService), nie ręcznie.
  Future<bool> getAxisInverted() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_axisInvertedKey) ?? false;
  }

  Future<void> setAxisInverted(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_axisInvertedKey, value);
  }

  Future<double> getQuietTolerance() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getDouble(_quietToleranceKey) ?? defaultQuietTolerance;
    return value.clamp(minQuietTolerance, maxQuietTolerance);
  }

  Future<void> setQuietTolerance(double value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(
      _quietToleranceKey,
      value.clamp(minQuietTolerance, maxQuietTolerance),
    );
  }

  Future<double> getQuietDurationSeconds() async {
    final prefs = await SharedPreferences.getInstance();
    final value =
        prefs.getDouble(_quietDurationSecondsKey) ?? defaultQuietDurationSeconds;
    return value.clamp(minQuietDurationSeconds, maxQuietDurationSeconds);
  }

  Future<void> setQuietDurationSeconds(double value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(
      _quietDurationSecondsKey,
      value.clamp(minQuietDurationSeconds, maxQuietDurationSeconds),
    );
  }

  Future<double> getMinArmDelayFraction() async {
    final prefs = await SharedPreferences.getInstance();
    final value =
        prefs.getDouble(_minArmDelayFractionKey) ?? defaultMinArmDelayFraction;
    return value.clamp(minMinArmDelayFraction, maxMinArmDelayFraction);
  }

  Future<void> setMinArmDelayFraction(double value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(
      _minArmDelayFractionKey,
      value.clamp(minMinArmDelayFraction, maxMinArmDelayFraction),
    );
  }

  Future<double> getMinSustainedMotionSeconds() async {
    final prefs = await SharedPreferences.getInstance();
    final value =
        prefs.getDouble(_minSustainedMotionSecondsKey) ??
        defaultMinSustainedMotionSeconds;
    return value.clamp(
      minMinSustainedMotionSeconds,
      maxMinSustainedMotionSeconds,
    );
  }

  Future<void> setMinSustainedMotionSeconds(double value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(
      _minSustainedMotionSecondsKey,
      value.clamp(minMinSustainedMotionSeconds, maxMinSustainedMotionSeconds),
    );
  }
}
