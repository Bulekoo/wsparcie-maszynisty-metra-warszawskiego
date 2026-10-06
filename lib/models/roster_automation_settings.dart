import 'crew_roster.dart';

/// Grupa dni tygodnia dla reguł zamiany obiegów w okresie wakacyjnym —
/// poniedziałek-czwartek mają wspólną tabelę, piątek/sobota/niedziela mają
/// każdy swoją.
enum RosterWeekdayGroup {
  monThu('Pon-czw'),
  friday('Piątek'),
  saturday('Sobota'),
  sunday('Niedziela');

  final String label;
  const RosterWeekdayGroup(this.label);
}

RosterWeekdayGroup rosterWeekdayGroupFor(DateTime date) {
  switch (date.weekday) {
    case DateTime.monday:
    case DateTime.tuesday:
    case DateTime.wednesday:
    case DateTime.thursday:
      return RosterWeekdayGroup.monThu;
    case DateTime.friday:
      return RosterWeekdayGroup.friday;
    case DateTime.saturday:
      return RosterWeekdayGroup.saturday;
    default:
      return RosterWeekdayGroup.sunday;
  }
}

typedef SwapRules = Map<String, Map<RosterWeekdayGroup, Map<int, int>>>;

/// Reguły automatycznego przydziału obiegów drużynom, konfigurowane przez
/// administratora (jeden współdzielony dokument, patrz
/// [RosterAutomationSettingsService]).
///
/// Zasada bazowa (zawsze, dla każdej drużyny): obieg = numer drużyny — patrz
/// [arabicNumberForTeamId]. Drużyny 1-13 są jedynymi, dla których obieg w
/// ogóle zmienia się dzień do dnia — w okresie wakacyjnym ([wakacyjny]) ich
/// obieg jest ŁAŃCUCHEM: [swapRules] mapuje obieg z dnia POPRZEDNIEGO na
/// obieg dzisiejszy (dla danej linii i grupy dni tygodnia, patrz
/// [RosterWeekdayGroup]) — kluczem nie jest stały numer drużyny, tylko jej
/// faktyczny obieg sprzed jednego dnia (patrz [resolveObiegForTeam]).
class RosterAutomationSettings {
  final bool wakacyjny;
  final SwapRules swapRules;

  const RosterAutomationSettings({
    this.wakacyjny = false,
    this.swapRules = const {},
  });

  /// Domyślne reguły M1, potwierdzone przez instruktora; M2 zostaje puste do
  /// uzupełnienia w panelu administratora.
  static const SwapRules defaultSwapRules = {
    'M1': {
      RosterWeekdayGroup.monThu: {4: 10, 5: 13, 6: 7, 7: 3, 8: 8, 9: 9},
      RosterWeekdayGroup.friday: {4: 11, 6: 4, 3: 2, 5: 1, 7: 9, 10: 10, 12: 7, 13: 12, 2: 13},
      RosterWeekdayGroup.saturday: {8: 11, 10: 4, 7: 2, 9: 1, 11: 9, 1: 10, 3: 7, 4: 12, 6: 13},
      RosterWeekdayGroup.sunday: {4: 12, 5: 11, 6: 10, 7: 7, 8: 3, 10: 8, 11: 9, 13: 13},
    },
    'M2': {
      RosterWeekdayGroup.monThu: {},
      RosterWeekdayGroup.friday: {},
      RosterWeekdayGroup.saturday: {},
      RosterWeekdayGroup.sunday: {},
    },
  };

  static const defaults = RosterAutomationSettings(wakacyjny: false, swapRules: defaultSwapRules);

  RosterAutomationSettings copyWith({bool? wakacyjny, SwapRules? swapRules}) => RosterAutomationSettings(
        wakacyjny: wakacyjny ?? this.wakacyjny,
        swapRules: swapRules ?? this.swapRules,
      );

  /// Tabela zamian dla jednej linii i grupy dni — zawsze zwraca mapę (pustą,
  /// jeśli nic nie skonfigurowano), żeby ekran edycji miał co renderować.
  Map<int, int> rulesFor(String line, RosterWeekdayGroup group) => swapRules[line]?[group] ?? const {};

  Map<String, dynamic> toMap() => {
        'wakacyjny': wakacyjny,
        'swapRules': swapRules.map(
          (line, byGroup) => MapEntry(line, {
            for (final g in RosterWeekdayGroup.values)
              g.name: (byGroup[g] ?? const {}).map((team, obieg) => MapEntry(team.toString(), obieg)),
          }),
        ),
      };

  factory RosterAutomationSettings.fromMap(Map<String, dynamic>? map) {
    if (map == null) return defaults;
    final rulesRaw = map['swapRules'] as Map?;
    if (rulesRaw == null) {
      return RosterAutomationSettings(wakacyjny: map['wakacyjny'] as bool? ?? false, swapRules: defaultSwapRules);
    }
    final swapRules = <String, Map<RosterWeekdayGroup, Map<int, int>>>{};
    for (final lineEntry in rulesRaw.entries) {
      final byGroupRaw = (lineEntry.value as Map?) ?? {};
      final byGroup = <RosterWeekdayGroup, Map<int, int>>{};
      for (final g in RosterWeekdayGroup.values) {
        final teamMapRaw = (byGroupRaw[g.name] as Map?) ?? {};
        byGroup[g] = teamMapRaw.map((k, v) => MapEntry(int.parse(k as String), (v as num).toInt()));
      }
      swapRules[lineEntry.key as String] = byGroup;
    }
    return RosterAutomationSettings(wakacyjny: map['wakacyjny'] as bool? ?? false, swapRules: swapRules);
  }
}

/// Rozwiązuje obieg drużyny na dany dzień wg reguł [settings] — patrz
/// dokumentację [RosterAutomationSettings]. Zwraca dwucyfrowy numer obiegu
/// jako string (np. `'07'`), null tylko dla drużyny instruktorów (dla niej
/// pojęcie "obieg" nie ma zastosowania), albo literał `'XX'` — patrz niżej.
///
/// Dla drużyn 1-13 w okresie wakacyjnym tabelki zamian to ŁAŃCUCH dzień po
/// dniu — kluczem wyszukania w tabelce danego dnia tygodnia nie jest stały
/// numer drużyny, tylko obieg, jaki TA SAMA drużyna faktycznie miała
/// POPRZEDNIEGO dnia ([previousObieg], patrz wywołania). Gdy [previousObieg]
/// nie jest znany (brak płachty z poprzedniego dnia, drużyny wtedy nie było,
/// albo pole było puste), punktem startowym jest po prostu numer drużyny.
/// Jeśli tabelka danego dnia tygodnia NIE MA reguły dla wyliczonego klucza
/// (puste miejsce w ustawieniach administratora), zwracamy `'XX'` zamiast
/// zgadywać obieg — instruktor musi wtedy uzupełnić go ręcznie.
String? resolveObiegForTeam({
  required RosterAutomationSettings settings,
  required String line,
  required String teamId,
  required DateTime date,
  int? previousObieg,
}) {
  final n = arabicNumberForTeamId(teamId);
  if (n == null) return null;
  if (settings.wakacyjny && n >= 1 && n <= 13) {
    final base = previousObieg ?? n;
    final resolved = settings.rulesFor(line, rosterWeekdayGroupFor(date))[base];
    return resolved == null ? 'XX' : resolved.toString().padLeft(2, '0');
  }
  return n.toString().padLeft(2, '0');
}

/// Obieg do AUTOUZUPEŁNIENIA pustego pola (tabelka płachty, patrz
/// `DutyRosterTableScreen._autoFillEmpty`) — jak [resolveObiegForTeam], z
/// jedną różnicą: [previousObiegByTeam] == null znaczy "wczorajszej płachty
/// nie udało się pobrać albo jej nie ma", i wtedy drużyny 1–13 w okresie
/// wakacyjnym dostają null (pole zostaje puste) zamiast obiegu policzonego
/// od numeru drużyny. Taki obieg wyglądałby w tabelce jak każdy poprawny,
/// a byłby zgadywany — maszynista dostałby zły obieg bez śladu, że coś
/// poszło nie tak. Pusta mapa (płachta jest, ale drużyny w niej nie było)
/// nadal daje udokumentowany fallback do numeru drużyny.
String? autoFillObiegForTeam({
  required RosterAutomationSettings settings,
  required String line,
  required String teamId,
  required DateTime date,
  required Map<String, int>? previousObiegByTeam,
}) {
  if (previousObiegByTeam == null && settings.wakacyjny) {
    final n = arabicNumberForTeamId(teamId);
    if (n != null && n >= 1 && n <= 13) return null;
  }
  return resolveObiegForTeam(
    settings: settings,
    line: line,
    teamId: teamId,
    date: date,
    previousObieg: previousObiegByTeam?[teamId],
  );
}
