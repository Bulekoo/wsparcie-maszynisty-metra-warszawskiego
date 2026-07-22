/// Typ dnia wolnego w komórce grafiku — pusty (`none`) oznacza, że komórka
/// pokazuje [GrafikCell.text] tak jak na papierze (numer zmiany, kod typu
/// "2/A1" czy "3/M1" gdy tego dnia praca jest w innej drużynie/na innej
/// stacji niż zwykle, albo kod nieobecności typu "UW"/"UWych"/"BHP"/"BO" —
/// tych kodów jest więcej niż da się z góry wymienić, więc trzymamy je jako
/// wolny tekst zamiast sztywnej listy). Pozostałe dwa to kolory z
/// papierowego grafiku: niebieski (zwykły dzień wolny) i żółty (dzień wolny
/// OTRZYMANY za przepracowaną niedzielę/święto) — to ręcznie prowadzona
/// informacja, nie coś wyliczalne z samej daty.
enum GrafikDayOffType { none, wolne, wolneZaSwieto }

extension GrafikDayOffTypeCode on GrafikDayOffType {
  String get code => switch (this) {
        GrafikDayOffType.none => 'none',
        GrafikDayOffType.wolne => 'wolne',
        GrafikDayOffType.wolneZaSwieto => 'wolneZaSwieto',
      };

  static GrafikDayOffType fromCode(String? code) => switch (code) {
        'wolne' => GrafikDayOffType.wolne,
        'wolneZaSwieto' => GrafikDayOffType.wolneZaSwieto,
        _ => GrafikDayOffType.none,
      };
}

/// Jedna komórka grafiku (jedna osoba, jeden dzień miesiąca).
class GrafikCell {
  final GrafikDayOffType dayOffType;
  final String text;

  const GrafikCell({this.dayOffType = GrafikDayOffType.none, this.text = ''});

  bool get isEmpty => dayOffType == GrafikDayOffType.none && text.isEmpty;

  Map<String, dynamic> toMap() => {
        'dayOffType': dayOffType.code,
        if (text.isNotEmpty) 'text': text,
      };

  factory GrafikCell.fromMap(Map<String, dynamic> map) => GrafikCell(
        dayOffType: GrafikDayOffTypeCode.fromCode(map['dayOffType'] as String?),
        text: map['text'] as String? ?? '',
      );
}

/// Jedna nazwana osoba w sekcji grafiku (drużynie albo rezerwie) — jeden
/// wiersz w tabeli, cały miesiąc. Prawdziwy papierowy grafik ma po kilka
/// (2-4) osób pod każdą drużyną — nie jeden wiersz na drużynę.
class GrafikPerson {
  final String id;
  final String name;
  final Map<int, GrafikCell> cellsByDay;

  const GrafikPerson({required this.id, required this.name, this.cellsByDay = const {}});

  GrafikPerson copyWithCell(int day, GrafikCell cell) {
    final next = Map<int, GrafikCell>.from(cellsByDay);
    if (cell.isEmpty) {
      next.remove(day);
    } else {
      next[day] = cell;
    }
    return GrafikPerson(id: id, name: name, cellsByDay: next);
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'cells': cellsByDay.map((day, cell) => MapEntry(day.toString(), cell.toMap())),
      };

  factory GrafikPerson.fromMap(Map<String, dynamic> map) {
    final rawCells = (map['cells'] as Map?) ?? {};
    return GrafikPerson(
      id: map['id'] as String? ?? '',
      name: map['name'] as String? ?? '',
      cellsByDay: rawCells.map(
        (day, cell) =>
            MapEntry(int.parse(day as String), GrafikCell.fromMap(Map<String, dynamic>.from(cell as Map))),
      ),
    );
  }
}

/// Zamienia etykietę sekcji rezerwowej (np. "Rezerwa A01", "Rezerwa
/// A11/A23", "1/PM5" — dokładnie jak podpisane na papierowym grafiku, RÓŻNE
/// stacje/grupy, nie jedna wspólna pula) na stabilny identyfikator — ta sama
/// znormalizowana etykieta zawsze trafia w tę samą sekcję, więc powtórny
/// import tej samej strony aktualizuje ją zamiast tworzyć duplikat.
String reserveSectionId(String label) {
  final normalized = label.toLowerCase().trim().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
  return 'reserve_$normalized';
}

/// Jedna sekcja grafiku: albo drużyna (id = numer drużyny, tak jak w
/// płachcie dnia — patrz crew_roster.dart), albo jedna z NIEZALEŻNYCH grup
/// maszynistów rezerwowych — na prawdziwym grafiku rezerwa dzieli się na
/// kilka osobnych list wg przypisania (np. "Rezerwa A01", "Rezerwa A07",
/// "Rezerwa A11/A23", "1/PM5"), nie jedną wspólną pulę.
class GrafikSection {
  final String id;
  final String label;
  final bool isReserve;
  final List<GrafikPerson> people;

  const GrafikSection({
    required this.id,
    required this.label,
    this.isReserve = false,
    this.people = const [],
  });

  GrafikSection copyWithPeople(List<GrafikPerson> people) =>
      GrafikSection(id: id, label: label, isReserve: isReserve, people: people);

  Map<String, dynamic> toMap() => {
        'id': id,
        'label': label,
        'isReserve': isReserve,
        'people': people.map((p) => p.toMap()).toList(),
      };

  factory GrafikSection.fromMap(Map<String, dynamic> map) => GrafikSection(
        id: map['id'] as String? ?? '',
        // Starsze dane (sprzed podziału rezerwy na kilka grup) trzymały
        // jedną wspólną pulę pod stałym id "REZERWA" bez pola isReserve —
        // rozpoznajemy ją dalej, żeby nie zniknęła z widoku po migracji.
        isReserve: map['isReserve'] as bool? ?? map['id'] == 'REZERWA',
        label: map['label'] as String? ?? '',
        people: ((map['people'] as List?) ?? [])
            .map((p) => GrafikPerson.fromMap(Map<String, dynamic>.from(p as Map)))
            .toList(),
      );
}

/// Grafik miesięczny jednej linii — testowa, tabelaryczna alternatywa dla
/// grafików wgrywanych jako zdjęcia (patrz RosterEntry/RosterScreen). Cały
/// miesiąc to jeden dokument, tak jak płachta dnia w CrewRoster.
class MonthlySchedule {
  final String line;
  final int year;
  final int month; // 1-12
  final List<GrafikSection> sections;

  /// Godziny zmian wg kodu (np. "1" -> "5:00-13:00", "2/A1" -> "13:00-21:00")
  /// — przepisane z legendy pod każdą drużyną na papierowym grafiku. Wspólne
  /// dla całego miesiąca/linii, bo ten sam kod (np. "1/M1") oznacza te same
  /// godziny niezależnie od tego, w której sekcji się pojawia.
  final Map<String, String> hourLegend;

  const MonthlySchedule({
    required this.line,
    required this.year,
    required this.month,
    this.sections = const [],
    this.hourLegend = const {},
  });

  MonthlySchedule copyWithSections(List<GrafikSection> sections) =>
      MonthlySchedule(line: line, year: year, month: month, sections: sections, hourLegend: hourLegend);

  MonthlySchedule copyWithLegend(Map<String, String> hourLegend) =>
      MonthlySchedule(line: line, year: year, month: month, sections: sections, hourLegend: hourLegend);

  Map<String, dynamic> toFirestore() => {
        'line': line,
        'year': year,
        'month': month,
        'sections': sections.map((s) => s.toMap()).toList(),
        'hourLegend': hourLegend,
      };

  factory MonthlySchedule.fromFirestore(Map<String, dynamic> data) => MonthlySchedule(
        line: data['line'] as String,
        year: data['year'] as int,
        month: data['month'] as int,
        sections: ((data['sections'] as List?) ?? [])
            .map((s) => GrafikSection.fromMap(Map<String, dynamic>.from(s as Map)))
            .toList(),
        hourLegend: Map<String, String>.from((data['hourLegend'] as Map?) ?? {}),
      );

  static String docIdFor(String line, int year, int month) =>
      '${line}_${year}_${month.toString().padLeft(2, '0')}';
}

/// Wielkanoc wg algorytmu Meeusa/Jonesa/Butchera (kalendarz gregoriański) —
/// potrzebna do policzenia ruchomych świąt (Poniedziałek Wielkanocny,
/// Zielone Świątki, Boże Ciało), których daty zależą od Wielkanocy.
DateTime _easterSunday(int year) {
  final a = year % 19;
  final b = year ~/ 100;
  final c = year % 100;
  final d = b ~/ 4;
  final e = b % 4;
  final f = (b + 8) ~/ 25;
  final g = (b - f + 1) ~/ 3;
  final h = (19 * a + b - d - g + 15) % 30;
  final i = c ~/ 4;
  final k = c % 4;
  final l = (32 + 2 * e + 2 * i - h - k) % 7;
  final m = (a + 11 * h + 22 * l) ~/ 451;
  final month = (h + l - 7 * m + 114) ~/ 31;
  final day = ((h + l - 7 * m + 114) % 31) + 1;
  return DateTime(year, month, day);
}

/// Polskie dni ustawowo wolne od pracy — stałe daty plus ruchome święta
/// liczone względem Wielkanocy. Używane wyłącznie jako podpowiedź w UI
/// (podświetlenie kolumny dnia), nie jako źródło prawdy zapisywane w danych
/// — to, czy dany dzień faktycznie jest wolny/przepracowany, i tak zależy
/// od ręcznego wpisu w komórce.
bool isPolishHoliday(DateTime date) {
  final d = DateTime(date.year, date.month, date.day);
  final fixed = {
    DateTime(d.year, 1, 1), // Nowy Rok
    DateTime(d.year, 1, 6), // Trzech Króli
    DateTime(d.year, 5, 1), // Święto Pracy
    DateTime(d.year, 5, 3), // Święto Konstytucji 3 Maja
    DateTime(d.year, 8, 15), // Wniebowzięcie NMP
    DateTime(d.year, 11, 1), // Wszystkich Świętych
    DateTime(d.year, 11, 11), // Święto Niepodległości
    DateTime(d.year, 12, 25), // Boże Narodzenie
    DateTime(d.year, 12, 26), // Drugi dzień Bożego Narodzenia
  };
  if (fixed.contains(d)) return true;
  final easter = _easterSunday(d.year);
  final movable = {
    easter.add(const Duration(days: 1)), // Poniedziałek Wielkanocny
    easter.add(const Duration(days: 49)), // Zielone Świątki
    easter.add(const Duration(days: 60)), // Boże Ciało
  };
  return movable.contains(d);
}

/// Czerwone tło kolumny (niedziela/święto) — sama komórka i tak pokazuje
/// normalną treść (numer zmiany, kod), to tylko podpowiedź koloru tła,
/// dokładnie jak na papierowym grafiku.
bool isGrafikRedDay(DateTime date) => date.weekday == DateTime.sunday || isPolishHoliday(date);

/// Zielone/oliwkowe tło kolumny soboty — jak na papierowym grafiku, gdzie
/// cała kolumna soboty jest inaczej podbarwiona niż zwykłe dni robocze.
bool isGrafikSaturday(DateTime date) => date.weekday == DateTime.saturday;
