enum ObiegType { normalny, dodatek, szczytowy, rezerwa }

extension ObiegTypeFromNumber on String {
  /// Wyznacza typ obiegu na podstawie prefiksu jego numeru:
  /// D = dodatek, S = pociąg szczytowy, RR = rezerwa ruchowa, bez prefiksu = normalny.
  ObiegType get obiegType {
    if (startsWith('RR')) return ObiegType.rezerwa;
    if (startsWith('D')) return ObiegType.dodatek;
    if (startsWith('S')) return ObiegType.szczytowy;
    return ObiegType.normalny;
  }
}

extension ObiegTypeLabel on ObiegType {
  String get label {
    switch (this) {
      case ObiegType.normalny:
        return '';
      case ObiegType.dodatek:
        return 'dodatek';
      case ObiegType.szczytowy:
        return 'pociąg szczytowy';
      case ObiegType.rezerwa:
        return 'rezerwa ruchowa';
    }
  }
}
