/// Roboczy stan formularza wydawania rozkazu szczególnego — to, co wydający
/// już zaznaczył i wpisał, zanim rozkaz powstanie.
///
/// Osobno od ekranu, bo to tutaj zapadają decyzje, od których zależy treść
/// rozkazu: co jest zaznaczone, czego brakuje i jaki dokument z tego wyjdzie.
/// Dzięki temu da się je sprawdzić testem bez stawiania widgetów, a ekran
/// tylko wyświetla i przekazuje wpisane znaki.
///
/// Brzmienie punktów NIE jest tu nigdzie wpisane — wszystko idzie przez wzór
/// (special_order_template.dart) i [SpecialOrderClause.fromTemplate], tak
/// samo dla podglądu, jak dla wydanego rozkazu.
library;

import '../../models/crew_roster.dart';
import '../../models/shift.dart';
import '../../models/special_order.dart';
import '../../models/special_order_template.dart';
import '../../utils/crew_roster_matching.dart';
import '../../utils/roster_codes.dart';

/// Co widać w podglądzie w miejscu pola, którego wydający jeszcze nie
/// uzupełnił. Tylko podgląd: rozkazu z pustym polem nie da się wydać (patrz
/// [SpecialOrderDraft.validate]), więc ten znak nigdy nie trafia do bazy.
const kOrderPreviewPlaceholder = '…';

/// Godzina GG:MM — tak samo, jak na rozkazie.
String formatOrderTime(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Data dd.MM.yyyy — tak samo, jak w nagłówku rozkazu.
String formatOrderDate(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year.toString().padLeft(4, '0')}';

/// Godzina i minuta z ręcznego wpisu. Przyjmuje `14:06`, `9:05`, `14.06` i
/// `1406`; cokolwiek innego to `null`. Bez separatora wymagane są cztery
/// cyfry: `146` mogłoby znaczyć 1:46 albo 14:06, a na rozkazie nie wolno
/// zgadywać — lepiej zatrzymać wydanie niż zapisać godzinę, której nikt nie
/// podał.
({int hour, int minute})? _parseHourMinute(String raw) {
  final text = raw.trim();
  final match = RegExp(r'^(\d{1,2})[:.](\d{2})$').firstMatch(text) ?? RegExp(r'^(\d{2})(\d{2})$').firstMatch(text);
  if (match == null) return null;
  final h = int.parse(match.group(1)!);
  final m = int.parse(match.group(2)!);
  if (h > 23 || m > 59) return null;
  return (hour: h, minute: m);
}

/// Godzina w postaci zapisywanej na rozkazie (GG:MM) albo `null`, gdy wpisu
/// nie da się jednoznacznie odczytać. Jeden parser dla „Przekazał … godz." i
/// dla pól typu godzina w treści rozkazu — żeby `14.06` nie było raz godziną,
/// a raz dowolnym tekstem.
String? normalizeOrderTime(String raw) {
  final parsed = _parseHourMinute(raw);
  if (parsed == null) return null;
  return '${parsed.hour.toString().padLeft(2, '0')}:${parsed.minute.toString().padLeft(2, '0')}';
}

/// Godzina wpisana ręcznie („Przekazał … godz.") jako chwila w dniu [day];
/// `null`, gdy wpisu nie da się odczytać (patrz [normalizeOrderTime]).
DateTime? parseOrderTime(String raw, DateTime day) {
  final parsed = _parseHourMinute(raw);
  if (parsed == null) return null;
  final at = DateTime(day.year, day.month, day.day, parsed.hour, parsed.minute);
  // Rozkaz wydawany tuż po północy, przekazany tuż przed nią: godzina
  // „23:58" należy do wczoraj, a nie do końca dzisiejszej doby.
  return at.difference(day).inHours >= 12 ? at.subtract(const Duration(days: 1)) : at;
}

String _joinObiegTrain(String obieg, String train) {
  final o = obieg.trim();
  final t = train.trim();
  if (o.isEmpty) return t;
  if (t.isEmpty) return o;
  return '$o/$t';
}

/// „dla pociągu …" w formacie płachty: obieg/pociąg — z numerów ZAPISANYCH
/// PRZY ROZPOCZĘCIU SŁUŻBY. Gdy służba ma tylko jedno z nich — samo to; gdy
/// żadnego — pusto (wydający wpisze ręcznie). Bieżący numer z płachty daje
/// [resolveShiftTrain].
String shiftTrainLabel(Shift shift) => _joinObiegTrain(shift.obiegNumber ?? '', shift.trainNumber ?? '');

/// Dzień płachty, na której szukamy drużyny danej służby — dzień jej
/// rozpoczęcia, tak samo jak u maszynisty (ShiftProvider._watchRoster).
String shiftRosterDate(Shift shift) => SpecialOrder.dateKey(shift.startedAt);

/// Bieżący obieg/pociąg służby.
///
/// Numery na dokumencie służby są zamrożone przy jej rozpoczęciu; gdy
/// instruktor zmieni w ciągu dnia numer pociągu na płachcie, maszynista widzi
/// już nowy (ShiftProvider.currentTrainNumber), a dyspozytor — patrząc na
/// stary — mógłby wskazać nie tego maszynistę. Dlatego bierzemy numer z
/// żywej płachty [roster], dopasowując drużynę po numerze służbowym, tak
/// samo jak reszta aplikacji. Gdy płachty nie ma albo służby nie da się na
/// niej znaleźć, zostaje numer z rozpoczęcia służby i `fromRoster == false`
/// — ekran MUSI to wtedy napisać („wg rozpoczęcia służby — sprawdź").
///
/// Za dopasowanie uznajemy tylko pełny kod: z numerem pociągu i z
/// prawdziwym obiegiem. Maszynista (ShiftProvider.currentTrainNumber) przy
/// kodzie bez części pociągu widzi numer z rozpoczęcia służby — gdyby
/// dyspozytor widział wtedy „05" albo „XX/023" jako „bieżący numer z
/// płachty", obaj patrzyliby na różne numery, a żaden nie dostałby
/// ostrzeżenia. Obieg-zaślepka [kObiegPlaceholder] znaczy „do uzupełnienia".
({String label, bool fromRoster}) resolveShiftTrain(Shift shift, CrewRoster? roster) {
  final serviceNumber = (shift.serviceNumber ?? '').trim();
  if (roster != null && serviceNumber.isNotEmpty) {
    final code = (findTeamForServiceNumber(roster, serviceNumber)?.obiegAndTrain ?? '').trim();
    final obieg = obiegPart(code).trim();
    final train = trainPart(code).trim();
    if (obieg.isNotEmpty && train.isNotEmpty && obieg.toUpperCase() != kObiegPlaceholder) {
      return (label: _joinObiegTrain(obieg, train), fromRoster: true);
    }
  }
  return (label: shiftTrainLabel(shift), fromRoster: false);
}

/// Klucz porównania etykiet obieg/pociąg: liczby bez zer wiodących. Płachta
/// pisze „05/023", dokument służby „5/23" — to ten sam pociąg, a porównanie
/// tekstu przepuściłoby powtórzoną etykietę bez ostrzeżenia.
String _trainLabelKey(String label) => [
      for (final part in label.split('/'))
        int.tryParse(part.trim())?.toString() ?? part.trim().toUpperCase(),
    ].join('/');

/// Aktywne służby, którym można wydać rozkaz z miejsca [place].
///
/// Tylko służby ZA NASTAWNIKIEM: rozkaz dostaje maszynista prowadzący
/// pociąg, a instruktor czy mistrz pełniący danego dnia swoją funkcję też ma
/// „aktywną służbę", choć niczego nie prowadzi. M1 i M2 zawężają listę do
/// swojej linii; STP nie zawęża — na stację techniczno-postojową zjeżdżają
/// pociągi, których służba jest zapisana na linii.
List<Shift> shiftsForOrderPlace(Iterable<Shift> shifts, SpecialOrderPlace place) {
  final line = switch (place) {
    SpecialOrderPlace.m1 => 'M1',
    SpecialOrderPlace.m2 => 'M2',
    SpecialOrderPlace.stp => null,
  };
  final result = [
    for (final s in shifts)
      if (s.status == ShiftStatus.active &&
          s.isDriverShift &&
          s.uid.isNotEmpty &&
          (line == null || s.lineName.trim().toUpperCase() == line))
        s,
  ];
  int obiegOf(Shift s) => int.tryParse((s.obiegNumber ?? '').trim()) ?? 1 << 30;
  result.sort((a, b) {
    final byObieg = obiegOf(a).compareTo(obiegOf(b));
    if (byObieg != 0) return byObieg;
    final byLabel = shiftTrainLabel(a).compareTo(shiftTrainLabel(b));
    return byLabel != 0 ? byLabel : a.driverName.compareTo(b.driverName);
  });
  return result;
}

/// Aktywna służba jako możliwy adresat rozkazu — z bieżącym numerem pociągu
/// i z tym, co wydający musi o nim wiedzieć, zanim go wskaże.
class OrderRecipientCandidate {
  final Shift shift;

  /// Obieg/pociąg pokazywany na kaflu i podpowiadany w „dla pociągu".
  final String trainLabel;

  /// Numer pochodzi z żywej płachty. `false` = z rozpoczęcia służby (płachty
  /// nie ma albo służby nie dało się na niej dopasować) — do sprawdzenia.
  final bool trainFromRoster;

  /// Nazwiska maszynistów INNYCH aktywnych służb z tą samą etykietą
  /// obieg/pociąg. Niepuste = sam numer pociągu nie wskazuje jednoznacznie
  /// adresata i trzeba patrzeć na nazwisko.
  final List<String> sameLabelDrivers;

  const OrderRecipientCandidate({
    required this.shift,
    required this.trainLabel,
    required this.trainFromRoster,
    this.sameLabelDrivers = const [],
  });

  /// Służba bez nazwiska maszynisty nie może być adresatem: rozkaz miałby
  /// „Otrzymał:  —" i nikt nie umiałby powiedzieć, kto go potwierdził.
  bool get hasDriverName => shift.driverName.trim().isNotEmpty;

  bool get hasDuplicateLabel => sameLabelDrivers.isNotEmpty;
}

/// Adresaci do wyboru dla miejsca [place]: służby z [shiftsForOrderPlace] z
/// bieżącym numerem pociągu ([rosterOf] podaje płachtę dnia dla służby albo
/// `null`), posortowane po obiegu, z oznaczeniem powtórzonych etykiet.
List<OrderRecipientCandidate> orderRecipientCandidates(
  Iterable<Shift> shifts,
  SpecialOrderPlace place, {
  CrewRoster? Function(Shift shift)? rosterOf,
}) {
  final resolved = [
    for (final s in shiftsForOrderPlace(shifts, place)) (shift: s, train: resolveShiftTrain(s, rosterOf?.call(s))),
  ];
  String nameOf(Shift s) => s.driverName.trim().isEmpty ? 'maszynista bez nazwiska' : s.driverName.trim();
  final result = [
    for (final r in resolved)
      OrderRecipientCandidate(
        shift: r.shift,
        trainLabel: r.train.label,
        trainFromRoster: r.train.fromRoster,
        sameLabelDrivers: r.train.label.trim().isEmpty
            ? const []
            : [
                for (final other in resolved)
                  if (!identical(other.shift, r.shift) &&
                      _trainLabelKey(other.train.label) == _trainLabelKey(r.train.label))
                    nameOf(other.shift),
              ],
      ),
  ];
  int obiegOf(OrderRecipientCandidate c) => int.tryParse(c.trainLabel.split('/').first.trim()) ?? 1 << 30;
  result.sort((a, b) {
    final byObieg = obiegOf(a).compareTo(obiegOf(b));
    if (byObieg != 0) return byObieg;
    final byLabel = a.trainLabel.compareTo(b.trainLabel);
    return byLabel != 0 ? byLabel : a.shift.driverName.compareTo(b.shift.driverName);
  });
  return result;
}

/// Punkt wzoru tak, jak pokazuje go formularz: brzmienie z wykropkowanymi
/// miejscami na wartości (jak na papierowym druku).
String orderClauseFormLabel(OrderClauseTemplate clause) =>
    clause.pattern.replaceAll(RegExp(r'\{\w+\}'), '……');

/// Krótkie wskazanie punktu w komunikacie błędu: dział i początek brzmienia.
String orderClauseShortLabel(SpecialOrderTemplate template, OrderClauseTemplate clause) {
  final label = orderClauseFormLabel(clause);
  final short = label.length > 48 ? '${label.substring(0, 48).trimRight()}…' : label;
  return 'pkt ${template.sectionOf(clause.id)?.number ?? '?'} „$short"';
}

/// Wiersz tabeli w formularzu. [id] jest stały przez cały czas życia wiersza
/// — po usunięciu środkowego wiersza pozostałe pola tekstowe muszą zostać
/// przy swoich wartościach, a nie „przeskoczyć" o jeden w górę.
class OrderDraftRow {
  final int id;
  final Map<String, String> values;

  OrderDraftRow(this.id, [Map<String, String> initial = const {}]) : values = {...initial};
}

/// Wynik sprawdzenia formularza. Pusty = rozkaz można wydać.
class SpecialOrderDraftProblems {
  /// Nie wybrano oznaczenia miejsca (M1/M2/STP).
  final String? place;
  final String? number;
  final String? trainLabel;
  final String? recipient;
  final String? relayed;

  /// Problem z treścią jako całością (nie zaznaczono żadnego punktu).
  final String? content;

  /// Identyfikator punktu → etykiety brakujących pól (z
  /// [missingOrderClauseFields]).
  final Map<String, List<String>> missingByClause;

  /// Identyfikator punktu → etykiety pól typu godzina z wpisem, którego nie
  /// da się odczytać jako GG:MM.
  final Map<String, List<String>> invalidByClause;

  /// Wszystko razem, zdaniami — do zbiorczej listy nad przyciskiem.
  final List<String> summary;

  const SpecialOrderDraftProblems({
    this.place,
    this.number,
    this.trainLabel,
    this.recipient,
    this.relayed,
    this.content,
    this.missingByClause = const {},
    this.invalidByClause = const {},
    this.summary = const [],
  });

  bool get isEmpty => summary.isEmpty;
}

class SpecialOrderDraft {
  SpecialOrderKind kind;

  /// Oznaczenie miejsca. `null` = jeszcze nie wybrano. Celowo BEZ wartości
  /// domyślnej: numeracja i lista służb zależą od miejsca, więc „M1" wpisane
  /// z automatu dawałoby dyspozytorowi M2 cudzy numer i cudzą listę pociągów,
  /// zanim cokolwiek zauważy.
  SpecialOrderPlace? place;

  /// Stacja — tylko gdy rozkaz wydaje dyżurny stacji.
  String station = '';
  String number = '';
  String trainLabel = '';
  String recipientUid = '';
  String recipientName = '';
  String relayedByName = '';

  /// Godzina przekazania tak, jak ją wpisano (GG:MM).
  String relayedTime = '';

  /// Punkty rozkazu-pierwowzoru, których nie dało się przenieść (nie ma ich
  /// w obecnym wzorze) — patrz [SpecialOrderDraft.copyOf].
  final List<String> notCopied = [];

  /// Wzór zmienił się od wydania rozkazu-pierwowzoru: przeniesione punkty
  /// mają już nowe brzmienie i trzeba je przeczytać w podglądzie.
  bool templateChangedSinceSource = false;

  // Stan punktów obu rodzajów naraz (identyfikatory `s…` i `o…` się nie
  // pokrywają): pomyłkowe przełączenie S → O → S nie kasuje wpisanej treści.
  final Set<String> _selected = {};
  final Map<String, Map<String, String>> _values = {};
  final Map<String, List<OrderDraftRow>> _rows = {};
  int _nextRowId = 0;

  SpecialOrderDraft({this.kind = SpecialOrderKind.s, this.place});

  /// „Wydaj taki sam innemu pociągowi": ta sama treść i nagłówek miejsca,
  /// ale BEZ numeru, pociągu, adresata i „Przekazał" — to inny rozkaz, dla
  /// innego maszynisty, z własnym numerem.
  factory SpecialOrderDraft.copyOf(SpecialOrder source) {
    final draft = SpecialOrderDraft(kind: source.kind, place: source.place)..station = source.station;
    final template = draft.template;
    draft.templateChangedSinceSource = source.templateVersion != template.version;
    for (final clause in source.clauses) {
      final definition = template.clause(clause.templateId);
      if (definition == null) {
        draft.notCopied.add(clause.text);
        continue;
      }
      draft._selected.add(definition.id);
      draft._values[definition.id] = {for (final f in definition.fields) f.key: clause.values[f.key] ?? ''};
      if (definition.table != null) {
        draft._rows[definition.id] = [for (final row in clause.rows) OrderDraftRow(draft._nextRowId++, row)];
      }
    }
    return draft;
  }

  SpecialOrderTemplate get template => specialOrderTemplateFor(kind);

  bool isSelected(String clauseId) => _selected.contains(clauseId);

  /// Zaznaczone punkty BIEŻĄCEGO rodzaju, w kolejności wzoru (nie klikania)
  /// — rozkaz ma układ papierowego druku.
  List<OrderClauseTemplate> get selectedClauses => [
        for (final c in template.allClauses)
          if (_selected.contains(c.id)) c,
      ];

  /// Czy wydający zaczął już składać treść — po tym ekran poznaje, że
  /// wyjście z formularza coś by skasowało.
  bool get hasContent => selectedClauses.isNotEmpty;

  void setSelected(String clauseId, bool selected) {
    if (!selected) {
      _selected.remove(clauseId);
      return;
    }
    _selected.add(clauseId);
    // Punkt z tabelą od razu dostaje pierwszy wiersz: bez niego zaznaczenie
    // nie pokazałoby żadnego pola i nie byłoby widać, co trzeba wpisać.
    final definition = template.clause(clauseId);
    if (definition?.table != null && rowsOf(clauseId).isEmpty) addRow(clauseId);
  }

  String valueOf(String clauseId, String key) => _values[clauseId]?[key] ?? '';

  void setValue(String clauseId, String key, String value) => (_values[clauseId] ??= {})[key] = value;

  List<OrderDraftRow> rowsOf(String clauseId) => List.unmodifiable(_rows[clauseId] ?? const <OrderDraftRow>[]);

  OrderDraftRow addRow(String clauseId) {
    final row = OrderDraftRow(_nextRowId++);
    (_rows[clauseId] ??= []).add(row);
    return row;
  }

  void removeRow(String clauseId, int rowId) => _rows[clauseId]?.removeWhere((r) => r.id == rowId);

  void setCell(String clauseId, int rowId, String key, String value) {
    for (final row in _rows[clauseId] ?? const <OrderDraftRow>[]) {
      if (row.id == rowId) row.values[key] = value;
    }
  }

  void setRecipient(Shift shift) {
    recipientUid = shift.uid;
    recipientName = shift.driverName;
  }

  void clearRecipient() {
    recipientUid = '';
    recipientName = '';
  }

  /// Wartość pola w postaci, w jakiej trafi do rozkazu. Godzina dostaje
  /// zapis GG:MM (jądro jej nie formatuje — `14.06` i `1406` zostałyby na
  /// rozkazie tak, jak je wpisano); wpis nieczytelny zostaje bez zmian i
  /// zatrzymuje wydanie w [validate].
  static String _stored(OrderField field, String raw) =>
      field.type == OrderFieldType.time ? (normalizeOrderTime(raw) ?? raw) : raw;

  Map<String, String> _valuesFor(OrderClauseTemplate clause) => {
        for (final f in clause.fields) f.key: _stored(f, valueOf(clause.id, f.key)),
      };

  List<Map<String, String>> _rowsFor(OrderClauseTemplate clause) {
    final table = clause.table;
    if (table == null) return const [];
    return [
      for (final row in _rows[clause.id] ?? const <OrderDraftRow>[])
        {for (final c in table.columns) c.key: _stored(c, row.values[c.key] ?? '')},
    ];
  }

  /// Czego brakuje w jednym punkcie — etykiety pól, wprost z jądra.
  List<String> missingIn(OrderClauseTemplate clause) =>
      missingOrderClauseFields(clause, _valuesFor(clause), rows: _rowsFor(clause));

  /// Pola typu godzina z wpisem, którego nie da się odczytać jako GG:MM
  /// („25:99", „1", „14.6") — etykiety pól. Puste pola zgłasza [missingIn].
  List<String> invalidIn(OrderClauseTemplate clause) {
    bool bad(OrderField f, String raw) =>
        f.type == OrderFieldType.time && raw.trim().isNotEmpty && normalizeOrderTime(raw) == null;
    final invalid = <String>[
      for (final f in clause.fields)
        if (bad(f, valueOf(clause.id, f.key))) f.label,
    ];
    final table = clause.table;
    if (table != null) {
      for (final (i, row) in (_rows[clause.id] ?? const <OrderDraftRow>[]).indexed) {
        for (final c in table.columns) {
          if (bad(c, row.values[c.key] ?? '')) invalid.add('${c.label} (wiersz ${i + 1})');
        }
      }
    }
    return invalid;
  }

  SpecialOrderDraftProblems validate() {
    final summary = <String>[];
    String? placeProblem, numberProblem, trainProblem, recipientProblem, relayedProblem, contentProblem;

    if (place == null) {
      placeProblem = 'Wybierz oznaczenie miejsca: M1, M2 albo STP';
      summary.add('Nie wybrano oznaczenia miejsca (M1, M2 albo STP).');
    }
    if (number.trim().isEmpty) {
      numberProblem = 'Wpisz numer rozkazu';
      summary.add('Brak numeru rozkazu.');
    }
    if (recipientUid.isEmpty) {
      recipientProblem = 'Wybierz pociąg z listy aktywnych służb — rozkaz musi mieć adresata';
      summary.add('Nie wybrano adresata (pociągu z listy aktywnych służb).');
    } else if (recipientName.trim().isEmpty) {
      // Rozkaz bez nazwiska adresata miałby „Otrzymał:  —": nie byłoby
      // wiadomo, komu go wydano, ani kogo pytać o potwierdzenie.
      recipientProblem = 'Wybrana służba nie ma nazwiska maszynisty — taka służba nie może być adresatem rozkazu';
      summary.add('Wybrana służba nie ma nazwiska maszynisty — nie może być adresatem.');
    }
    if (trainLabel.trim().isEmpty) {
      trainProblem = 'Wpisz oznaczenie pociągu (obieg/pociąg)';
      summary.add('Brak oznaczenia pociągu („dla pociągu …").');
    }

    final missingByClause = <String, List<String>>{};
    final invalidByClause = <String, List<String>>{};
    final selected = selectedClauses;
    if (selected.isEmpty) {
      contentProblem = 'Zaznacz co najmniej jeden punkt rozkazu';
      summary.add('Nie zaznaczono żadnego punktu rozkazu.');
    }
    for (final clause in selected) {
      final missing = missingIn(clause);
      if (missing.isNotEmpty) {
        missingByClause[clause.id] = missing;
        summary.add('${orderClauseShortLabel(template, clause)} — brakuje: ${missing.join(', ')}.');
      }
      final invalid = invalidIn(clause);
      if (invalid.isNotEmpty) {
        invalidByClause[clause.id] = invalid;
        summary.add('${orderClauseShortLabel(template, clause)} — godzina w formacie GG:MM: ${invalid.join(', ')}.');
      }
    }

    final relayedName = relayedByName.trim();
    final relayedAt = relayedTime.trim();
    if (relayedAt.isNotEmpty && relayedName.isEmpty) {
      // Sama godzina nie pojawiłaby się na rozkazie (linia „Przekazał"
      // zaczyna się od nazwiska) — nie gubimy jej po cichu.
      relayedProblem = 'Podaj nazwisko przekazującego albo usuń godzinę';
    } else if (relayedAt.isNotEmpty && normalizeOrderTime(relayedAt) == null) {
      relayedProblem = 'Godzina przekazania w formacie GG:MM';
    }
    if (relayedProblem != null) summary.add('„Przekazał": $relayedProblem.');

    return SpecialOrderDraftProblems(
      place: placeProblem,
      number: numberProblem,
      trainLabel: trainProblem,
      recipient: recipientProblem,
      relayed: relayedProblem,
      content: contentProblem,
      missingByClause: missingByClause,
      invalidByClause: invalidByClause,
      summary: summary,
    );
  }

  SpecialOrder _compose({
    required SpecialOrderPlace place,
    required String issuedByUid,
    required String issuedByName,
    required DateTime now,
    required String placeholder,
  }) {
    String orPlaceholder(String v) => v.trim().isEmpty ? placeholder : v.trim();
    final clauses = [
      for (final clause in selectedClauses)
        SpecialOrderClause.fromTemplate(
          template,
          clause.id,
          values: _valuesFor(clause).map((k, v) => MapEntry(k, orPlaceholder(v))),
          rows: [
            for (final row in _rowsFor(clause)) row.map((k, v) => MapEntry(k, orPlaceholder(v))),
          ],
        ),
    ];
    final relayedName = relayedByName.trim();
    return SpecialOrder(
      kind: kind,
      templateVersion: template.version,
      place: place,
      // Kod stacji tak samo jak w punktach — wielkimi literami.
      station: normalizeOrderFieldValue(OrderFieldType.station, station),
      number: orPlaceholder(number),
      trainLabel: orPlaceholder(trainLabel),
      orderDate: SpecialOrder.dateKey(now),
      clauses: clauses,
      issuedByUid: issuedByUid,
      issuedByName: issuedByName,
      issuedAt: now,
      relayedByName: relayedName,
      relayedAt: relayedName.isEmpty ? null : parseOrderTime(relayedTime, now),
      recipientUid: recipientUid,
      recipientName: orPlaceholder(recipientName),
    );
  }

  /// Rozkaz do wydania. Wołać dopiero, gdy [validate] nic nie zgłasza —
  /// bez wybranego miejsca rzuca [StateError] (rozkazu „znikąd" nie ma).
  SpecialOrder build({required String issuedByUid, required String issuedByName, required DateTime now}) {
    final place = this.place;
    if (place == null) throw StateError('Rozkaz bez oznaczenia miejsca — najpierw validate()');
    return _compose(place: place, issuedByUid: issuedByUid, issuedByName: issuedByName, now: now, placeholder: '');
  }

  /// Rozkaz do PODGLĄDU: ta sama droga co [build], tylko puste jeszcze pola
  /// są wykropkowane. Gdy formularz jest kompletny, podgląd i wydany rozkaz
  /// mają identyczną treść — bo powstają tą samą funkcją. `null`, dopóki nie
  /// wybrano miejsca: dokument nie ma jak pokazać nagłówka bez M1/M2/STP, a
  /// zgadywanie go w podglądzie byłoby dokładnie tym, czego tu unikamy.
  SpecialOrder? preview({required String issuedByName, required DateTime now}) {
    final place = this.place;
    if (place == null) return null;
    return _compose(
      place: place,
      issuedByUid: '',
      issuedByName: issuedByName,
      now: now,
      placeholder: kOrderPreviewPlaceholder,
    );
  }
}
