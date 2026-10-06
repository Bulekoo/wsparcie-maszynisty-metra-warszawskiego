/// Stan autouzupełniania imienia/nazwiska i numeru maszynisty po numerze
/// ewidencyjnym w dialogach płachty (patrz DutyRosterScreen._ShiftDialog).
/// Czysta logika, bez kontrolerów — żeby dało się ją przetestować.
///
/// Numer ewidencyjny jest tożsamością osoby, więc dopóki pasuje do spisu
/// telefonów, nazwisko i numer maszynisty idą ze spisu. Ale gdy przestaje
/// pasować (korekta na kogoś spoza spisu, literówka, pośredni ciąg cyfr w
/// trakcie wpisywania), to co podstawiliśmy musi ZNIKNĄĆ: numer maszynisty
/// zawsze (inaczej na płachcie lądowałby cudzy numer prawa kierowania), a
/// nazwisko wrócić do tego, co instruktor wpisał ręcznie przed podmianą —
/// o ile sam go od tamtej pory nie zmienił.
class EvidenceAutofill {
  /// Nazwisko, które ostatnio podstawiliśmy my (null = nic nie podstawiono
  /// albo już to cofnięto). Porównanie z bieżącym polem mówi, czy
  /// instruktor je od tamtej pory ręcznie zmienił.
  String? _autofilledName;

  /// Co było w polu, zanim je nadpisaliśmy — do przywrócenia.
  String _nameBeforeAutofill = '';

  /// Jeden krok po zmianie numeru ewidencyjnego. [matchedName] i
  /// [matchedDriverNumber] to dane kontaktu ze spisu (null = brak
  /// dopasowania). Zwraca nazwisko do wpisania w pole (null = zostaw jak
  /// jest) i numer maszynisty do zapamiętania.
  ({String? name, String driverNumber}) onEvidenceChanged({
    required String currentName,
    required String? matchedName,
    required String? matchedDriverNumber,
  }) {
    final untouchedSinceAutofill =
        _autofilledName != null && currentName == _autofilledName;
    if (matchedName != null) {
      if (!untouchedSinceAutofill) _nameBeforeAutofill = currentName;
      _autofilledName = matchedName;
      return (name: matchedName, driverNumber: matchedDriverNumber ?? '');
    }
    String? restored;
    if (untouchedSinceAutofill) restored = _nameBeforeAutofill;
    _autofilledName = null;
    return (name: restored, driverNumber: '');
  }
}
