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
        return 'Dzień powszedni (pon-czw)';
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
}
