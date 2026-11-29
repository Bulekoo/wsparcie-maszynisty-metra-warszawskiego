/// Wzory rozkazów szczególnych „S" i „O" — treść formularzy, z których
/// dyspozytor lub dyżurny stacji składa rozkaz. Wzory są z góry ustalone:
/// wydający nie pisze rozkazu własnymi słowami, tylko zaznacza punkty i
/// uzupełnia w nich pola (numer semafora, toru, stacji…). Dlatego wzór to
/// DANE, a nie kod: formularz wydawania, podgląd i tekst pokazywany
/// maszyniście powstają z tej samej definicji, więc nie mogą się rozjechać.
///
/// Treść punktów jest przepisana ze wzorów podanych przez właściciela —
/// zmiana brzmienia to zmiana tej stałej i podbicie [version] wzoru.
/// Wydany rozkaz przechowuje gotowy tekst każdego punktu (patrz
/// SpecialOrderClause.text), więc późniejsza zmiana wzoru nie zmienia
/// treści rozkazów już wydanych.
library;

enum SpecialOrderKind { s, o }

extension SpecialOrderKindInfo on SpecialOrderKind {
  /// Kod w Firestore — kontrakt, nie zmieniać.
  String get code => switch (this) {
        SpecialOrderKind.s => 'S',
        SpecialOrderKind.o => 'O',
      };

  String get label => 'Rozkaz szczególny „$code"';

  static SpecialOrderKind? tryFromCode(String? code) {
    for (final k in SpecialOrderKind.values) {
      if (k.code == code) return k;
    }
    return null;
  }
}

/// Rodzaj pola do uzupełnienia w punkcie rozkazu. Decyduje o klawiaturze,
/// podpowiedzi i o tym, czy wartość jest zamieniana na wielkie litery —
/// NIE o walidacji treści: oznaczenia semaforów, torów i szlaków są takie,
/// jakie dyktuje wydający przez radio, i aplikacja nie ma ich słownika.
enum OrderFieldType {
  /// Semafor: litery stacji + numer, np. KY22.
  semaphore,

  /// Numer toru, np. 2.
  track,

  /// Kod stacji.
  station,

  /// Oznaczenie szlaku (albo numer toru i szlaku), np. B1.
  szlak,

  /// Kod semafora, kod stacji albo hektometr/km.
  location,

  /// Kilometr albo kod stacji.
  kmOrStation,

  /// Numer pociągu.
  train,

  /// Liczba minut.
  minutes,

  /// Godzina GG:MM.
  time,

  /// Prędkość w km/h.
  speed,

  /// Dowolny tekst wpisywany przez wydającego.
  text,
}

class OrderField {
  final String key;
  final String label;
  final OrderFieldType type;
  final String hint;

  const OrderField(this.key, this.label, this.type, {this.hint = ''});
}

/// Tabela w punkcie rozkazu (np. „zmniejszyć szybkość jazdy" w rozkazie O):
/// dowolna liczba wierszy o tych samych polach. Każdy wiersz renderuje się
/// osobną linią wg [rowPattern].
class OrderTable {
  final List<OrderField> columns;
  final String rowPattern;

  const OrderTable({required this.columns, required this.rowPattern});
}

/// Jeden punkt wzoru. [pattern] to brzmienie z miejscami na wartości w
/// postaci `{klucz}` — klucze odpowiadają [fields].
class OrderClauseTemplate {
  /// Stały identyfikator punktu (np. `s1a`) zapisywany w wydanym rozkazie.
  /// Kontrakt z bazą — nie zmieniać ani nie używać ponownie dla innej treści.
  final String id;
  final String pattern;
  final List<OrderField> fields;
  final OrderTable? table;

  const OrderClauseTemplate(this.id, this.pattern, {this.fields = const [], this.table});
}

/// Dział wzoru (np. „1. Zezwalam:"). [heading] może być pusty — działy 4 i 5
/// rozkazu S oraz 3 i 4 rozkazu O nie mają nagłówka, tylko numer.
class OrderSectionTemplate {
  final String number;
  final String heading;
  final List<OrderClauseTemplate> clauses;

  const OrderSectionTemplate(this.number, this.heading, this.clauses);

  String get title => heading.isEmpty ? '$number.' : '$number. $heading';
}

class SpecialOrderTemplate {
  final SpecialOrderKind kind;

  /// Podbijane przy każdej zmianie brzmienia lub pól — zapisywane w wydanym
  /// rozkazie, żeby było wiadomo, z którego wzoru powstał.
  final int version;
  final List<OrderSectionTemplate> sections;

  const SpecialOrderTemplate({required this.kind, required this.version, required this.sections});

  OrderClauseTemplate? clause(String id) {
    for (final s in sections) {
      for (final c in s.clauses) {
        if (c.id == id) return c;
      }
    }
    return null;
  }

  OrderSectionTemplate? sectionOf(String clauseId) {
    for (final s in sections) {
      if (s.clauses.any((c) => c.id == clauseId)) return s;
    }
    return null;
  }

  Iterable<OrderClauseTemplate> get allClauses => sections.expand((s) => s.clauses);
}

const _semafor = OrderField('semafor', 'Semafor', OrderFieldType.semaphore, hint: 'np. KY22');
const _tor = OrderField('tor', 'Tor nr', OrderFieldType.track, hint: 'np. 2');
const _stacja = OrderField('stacja', 'Stacja', OrderFieldType.station, hint: 'kod stacji');
const _od = OrderField('od', 'Od', OrderFieldType.location, hint: 'semafor, stacja lub km');
const _do = OrderField('do', 'Do', OrderFieldType.location, hint: 'semafor, stacja lub km');
const _odKm = OrderField('od', 'Od km/st.', OrderFieldType.kmOrStation, hint: 'km lub kod stacji');
const _doKm = OrderField('do', 'Do km/st.', OrderFieldType.kmOrStation, hint: 'km lub kod stacji');

/// Rozkaz szczególny „S".
const SpecialOrderTemplate kSpecialOrderTemplateS = SpecialOrderTemplate(
  kind: SpecialOrderKind.s,
  version: 1,
  sections: [
    OrderSectionTemplate('1', 'Zezwalam:', [
      OrderClauseTemplate(
        's1a',
        'przejechać obok wskazującego sygnał „STÓJ" (wątpliwy) semafora {semafor}',
        fields: [_semafor],
      ),
      OrderClauseTemplate(
        's1b',
        'przejechać przez wskazujące sygnał „STÓJ" odcinki AOP do najbliższej czynnej pętli SOP',
      ),
      OrderClauseTemplate(
        's1c',
        'wyjechać z toru stacyjnego nr {tor} nie posiadającego semafora',
        fields: [_tor],
      ),
      OrderClauseTemplate(
        's1d',
        'wjechać z toru szlakowego {szlak}',
        fields: [OrderField('szlak', 'Tor szlakowy', OrderFieldType.szlak, hint: 'np. B1')],
      ),
    ]),
    OrderSectionTemplate('2', 'Zezwalam wjechać:', [
      OrderClauseTemplate(
        's2a',
        'na tor szlakowy {szlak} w kierunku niewłaściwym',
        fields: [
          OrderField('szlak', 'Tor szlakowy', OrderFieldType.szlak, hint: 'kod szlaku lub numer toru i szlaku'),
        ],
      ),
      OrderClauseTemplate('s2b', 'na stację metra {stacja}', fields: [_stacja]),
      OrderClauseTemplate('s2c', 'na tor zajęty {tor}', fields: [_tor]),
      OrderClauseTemplate(
        's2d',
        'na tor szlakowy {tor} w celu wykonania pracy manewrowej',
        fields: [_tor],
      ),
    ]),
    OrderSectionTemplate('3', 'Nakazuję:', [
      OrderClauseTemplate(
        's3a',
        'zatrzymać się przed następnym w kierunku jazdy semaforem {semafor} na stacji {stacja}',
        fields: [_semafor, _stacja],
      ),
      OrderClauseTemplate('s3b', 'zatrzymać się przy peronie stacji metra {stacja}', fields: [_stacja]),
      OrderClauseTemplate('s3c', 'zatrzymać się na torze {tor}', fields: [_tor]),
    ]),
    OrderSectionTemplate('4', '', [
      OrderClauseTemplate('s4a', 'Tor {tor} od {od} do {do} jest zamknięty', fields: [_tor, _od, _do]),
      OrderClauseTemplate(
        's4b',
        'Na torze {tor} od {od} do {do} prowadzony jest ruch dwukierunkowy do odwołania',
        fields: [_tor, _od, _do],
      ),
    ]),
    OrderSectionTemplate('5', '', [
      OrderClauseTemplate(
        's5a',
        'Inne polecenia: {tresc}',
        fields: [OrderField('tresc', 'Treść polecenia', OrderFieldType.text)],
      ),
    ]),
  ],
);

/// Rozkaz szczególny „O".
const SpecialOrderTemplate kSpecialOrderTemplateO = SpecialOrderTemplate(
  kind: SpecialOrderKind.o,
  version: 1,
  sections: [
    OrderSectionTemplate('1', 'Nakazuję:', [
      OrderClauseTemplate(
        'o1a',
        'jechać ostrożnie, trzecia szyna toru {tor} pod napięciem od km/st. {od} do km/st. {do}',
        fields: [_tor, _odKm, _doKm],
      ),
      OrderClauseTemplate(
        'o1b',
        'wykonać jazdę próbną od km/st. {od} do km/st. {do} po przerwie w ruchu pasażerskim',
        fields: [_odKm, _doKm],
      ),
      OrderClauseTemplate('o1c', 'wykonać pracę pociągu pogotowia, zgodnie z ustnym poleceniem'),
      OrderClauseTemplate(
        'o1d',
        'wykonać pracę pociągu doświadczalnego w pętli {petla}',
        fields: [OrderField('petla', 'Pętla', OrderFieldType.text, hint: 'np. A1-A7-A1')],
      ),
      OrderClauseTemplate(
        'o1e',
        'wykonać pracę pociągu wahadłowego pomiędzy stacjami {stacje}',
        fields: [OrderField('stacje', 'Stacje', OrderFieldType.text, hint: 'np. A1-A7-A1')],
      ),
      OrderClauseTemplate(
        'o1f',
        'zmniejszyć szybkość jazdy:',
        table: OrderTable(
          columns: [
            OrderField(
              'miejsce',
              'Na stacji metra / na szlaku pomiędzy stacjami metra',
              OrderFieldType.text,
              hint: 'np. na szlaku A7–A8',
            ),
            OrderField('od', 'Od km', OrderFieldType.kmOrStation),
            OrderField('do', 'Do km', OrderFieldType.kmOrStation),
            OrderField('predkosc', 'Do km/h', OrderFieldType.speed),
            OrderField('powod', 'Z powodu', OrderFieldType.text),
          ],
          rowPattern: '{miejsce} od km {od} do km {do} do {predkosc} km/h z powodu: {powod}',
        ),
      ),
    ]),
    OrderSectionTemplate('2', 'Zezwalam:', [
      OrderClauseTemplate(
        'o2a',
        'zatrzymać się na szlaku {szlak} na km {km} na minut {minuty} do godziny {godzina} '
            'i kontynuować jazdę {dalej}',
        fields: [
          OrderField('szlak', 'Szlak', OrderFieldType.szlak, hint: 'kod szlaku'),
          OrderField('km', 'Km', OrderFieldType.kmOrStation),
          OrderField('minuty', 'Minut', OrderFieldType.minutes),
          OrderField('godzina', 'Do godziny', OrderFieldType.time, hint: 'GG:MM'),
          OrderField('dalej', 'Kontynuować jazdę', OrderFieldType.text, hint: 'wypełnia dyspozytor'),
        ],
      ),
      OrderClauseTemplate(
        'o2b',
        'wjechać na tor zamknięty {tor} i prowadzić roboty na odcinku od km/st. {od} do km/st. {do}',
        fields: [_tor, _odKm, _doKm],
      ),
      OrderClauseTemplate(
        'o2c',
        'na wjazd na tor po {po}',
        fields: [OrderField('po', 'Po', OrderFieldType.text, hint: 'wypełnia wydający')],
      ),
      OrderClauseTemplate(
        'o2d',
        'przejechać bez zatrzymania przy peronie stacji {stacje}',
        fields: [OrderField('stacje', 'Stacje', OrderFieldType.text, hint: 'np. A1-A6')],
      ),
    ]),
    OrderSectionTemplate('3', '', [
      OrderClauseTemplate(
        'o3a',
        'Nie otrzymałem potwierdzenia przyjazdu poc. {pociag} do stacji {stacja} jechać na widoczność.',
        fields: [OrderField('pociag', 'Pociąg nr', OrderFieldType.train), _stacja],
      ),
    ]),
    OrderSectionTemplate('4', '', [
      OrderClauseTemplate(
        'o4a',
        'Inne polecenia: {tresc}',
        fields: [OrderField('tresc', 'Treść polecenia', OrderFieldType.text)],
      ),
    ]),
  ],
);

SpecialOrderTemplate specialOrderTemplateFor(SpecialOrderKind kind) => switch (kind) {
      SpecialOrderKind.s => kSpecialOrderTemplateS,
      SpecialOrderKind.o => kSpecialOrderTemplateO,
    };

/// Wartość pola w postaci zapisywanej i pokazywanej: bez spacji na końcach,
/// a oznaczenia (semafor, stacja, szlak, tor, pociąg) wielkimi literami —
/// tak, jak są wypisane na semaforach i w rozkładzie.
String normalizeOrderFieldValue(OrderFieldType type, String raw) {
  final v = raw.trim();
  return switch (type) {
    OrderFieldType.semaphore ||
    OrderFieldType.station ||
    OrderFieldType.szlak ||
    OrderFieldType.track ||
    OrderFieldType.train ||
    OrderFieldType.location ||
    OrderFieldType.kmOrStation =>
      v.toUpperCase(),
    OrderFieldType.minutes || OrderFieldType.time || OrderFieldType.speed || OrderFieldType.text => v,
  };
}

String _fill(String pattern, List<OrderField> fields, Map<String, String> values) {
  var out = pattern;
  for (final f in fields) {
    out = out.replaceAll('{${f.key}}', normalizeOrderFieldValue(f.type, values[f.key] ?? ''));
  }
  return out;
}

/// Czego brakuje, żeby punkt dało się wydać — puste pola i pusta tabela.
/// Zwraca etykiety brakujących pól (pusta lista = punkt kompletny).
List<String> missingOrderClauseFields(
  OrderClauseTemplate clause,
  Map<String, String> values, {
  List<Map<String, String>> rows = const [],
}) {
  final missing = <String>[];
  for (final f in clause.fields) {
    if ((values[f.key] ?? '').trim().isEmpty) missing.add(f.label);
  }
  final table = clause.table;
  if (table != null) {
    if (rows.isEmpty) {
      missing.add('co najmniej jeden wiersz tabeli');
    } else {
      for (var i = 0; i < rows.length; i++) {
        for (final c in table.columns) {
          if ((rows[i][c.key] ?? '').trim().isEmpty) missing.add('${c.label} (wiersz ${i + 1})');
        }
      }
    }
  }
  return missing;
}

/// Gotowe brzmienie punktu: wzór z wpisanymi wartościami; wiersze tabeli w
/// kolejnych liniach. To ten tekst trafia do wydanego rozkazu i to jego
/// potwierdza maszynista.
String renderOrderClause(
  OrderClauseTemplate clause,
  Map<String, String> values, {
  List<Map<String, String>> rows = const [],
}) {
  final head = _fill(clause.pattern, clause.fields, values);
  final table = clause.table;
  if (table == null || rows.isEmpty) return head;
  final lines = [for (final row in rows) '— ${_fill(table.rowPattern, table.columns, row)}'];
  return '$head\n${lines.join('\n')}';
}
