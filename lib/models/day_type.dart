enum DayType { powszedni, piatek, sobota, niedziela }

extension DayTypeCode on DayType {
  String get code {
    switch (this) {
      case DayType.powszedni:
        return 'powszedni';
      case DayType.piatek:
        return 'piatek';
      case DayType.sobota:
        return 'sobota';
      case DayType.niedziela:
        return 'niedziela';
    }
  }

  String get label {
    switch (this) {
      case DayType.powszedni:
        return 'Powszedni (pon-czw)';
      case DayType.piatek:
        return 'Piątek';
      case DayType.sobota:
        return 'Sobota';
      case DayType.niedziela:
        return 'Niedziela / święto';
    }
  }

  static DayType fromCode(String code) {
    return DayType.values.firstWhere((d) => d.code == code, orElse: () => DayType.powszedni);
  }

  /// Wyznacza typ dnia na podstawie daty kalendarzowej (bez uwzględnienia świąt).
  static DayType fromDate(DateTime date) {
    switch (date.weekday) {
      case DateTime.friday:
        return DayType.piatek;
      case DateTime.saturday:
        return DayType.sobota;
      case DateTime.sunday:
        return DayType.niedziela;
      default:
        return DayType.powszedni;
    }
  }

  /// Wyznacza typ dnia tak jak na płachcie/rozkładzie — rozkład dnia (np.
  /// piątkowy) trwa aż do ok. 3:00 w nocy KOLEJNEJ doby kalendarzowej (kursy
  /// nocne piątku jadą "z piątku na sobotę"), więc krótko po północy typ
  /// dnia NIE powinien jeszcze przeskoczyć na nowy dzień kalendarzowy.
  /// Używane wszędzie tam, gdzie typ dnia dobierany jest automatycznie na
  /// podstawie aktualnego czasu (patrz [serviceDay]) — ręczny wybór przez
  /// użytkownika (np. inny dzień z listy) nie przechodzi przez to.
  static DayType fromServiceDay(DateTime now) => fromDate(serviceDay(now));
}

/// Data "doby rozkładowej" dla [now] — dzisiejsza data kalendarzowa, ale
/// przed godziną 3:00 nad ranem wciąż WCZORAJSZA (bo to jeszcze trwający
/// rozkład poprzedniego dnia — patrz [DayTypeCode.fromServiceDay]).
DateTime serviceDay(DateTime now, {int cutoffHour = 3}) {
  final today = DateTime(now.year, now.month, now.day);
  return now.hour < cutoffHour ? today.subtract(const Duration(days: 1)) : today;
}
