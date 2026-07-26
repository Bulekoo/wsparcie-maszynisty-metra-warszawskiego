import 'package:cloud_firestore/cloud_firestore.dart';

import 'roster_strike.dart';
import 'train_number_change.dart';

/// Przydział jednej zmiany w drużynie — maszynista (obowiązkowy, gdy zmiana
/// jest obsadzona) i opcjonalnie kursant (nie zawsze jest).
class ShiftAssignment {
  final String machinistName;
  final String machinistEvidenceNumber;

  /// Numer maszynisty (numer prawa kierowania) — podstawiany automatycznie
  /// razem z imieniem i nazwiskiem, gdy numer służbowy pasuje do spisu
  /// telefonów; wyświetlany w nawiasie obok numeru służbowego.
  final String machinistDriverNumber;
  final String traineeName;
  final String traineeEvidenceNumber;
  final String traineeDriverNumber;

  /// Poprzedni maszynista tej zmiany, skreślony (np. urlop na żądanie) i
  /// zastąpiony kimś innym (patrz [RosterStrike]) — zostaje widoczny na
  /// płachcie zamiast znikać bez śladu.
  final RosterStrike? machinistStrike;

  const ShiftAssignment({
    this.machinistName = '',
    this.machinistEvidenceNumber = '',
    this.machinistDriverNumber = '',
    this.traineeName = '',
    this.traineeEvidenceNumber = '',
    this.traineeDriverNumber = '',
    this.machinistStrike,
  });

  bool get isEmpty =>
      machinistName.isEmpty &&
      machinistEvidenceNumber.isEmpty &&
      traineeName.isEmpty &&
      traineeEvidenceNumber.isEmpty;

  ShiftAssignment copyWith({RosterStrike? Function()? machinistStrike}) =>
      ShiftAssignment(
        machinistName: machinistName,
        machinistEvidenceNumber: machinistEvidenceNumber,
        machinistDriverNumber: machinistDriverNumber,
        traineeName: traineeName,
        traineeEvidenceNumber: traineeEvidenceNumber,
        traineeDriverNumber: traineeDriverNumber,
        machinistStrike: machinistStrike != null
            ? machinistStrike()
            : this.machinistStrike,
      );

  Map<String, dynamic> toMap() => {
    'machinistName': machinistName,
    'machinistEvidenceNumber': machinistEvidenceNumber,
    'machinistDriverNumber': machinistDriverNumber,
    'traineeName': traineeName,
    'traineeEvidenceNumber': traineeEvidenceNumber,
    'traineeDriverNumber': traineeDriverNumber,
    if (machinistStrike != null) 'machinistStrike': machinistStrike!.toMap(),
  };

  factory ShiftAssignment.fromMap(Map<String, dynamic>? map) => ShiftAssignment(
    machinistName: map?['machinistName'] as String? ?? '',
    machinistEvidenceNumber: map?['machinistEvidenceNumber'] as String? ?? '',
    machinistDriverNumber: map?['machinistDriverNumber'] as String? ?? '',
    traineeName: map?['traineeName'] as String? ?? '',
    traineeEvidenceNumber: map?['traineeEvidenceNumber'] as String? ?? '',
    traineeDriverNumber: map?['traineeDriverNumber'] as String? ?? '',
    machinistStrike: RosterStrike.fromMap(
      map?['machinistStrike'] as Map<String, dynamic>?,
    ),
  );
}

/// Jedna drużyna na "płachcie" — obsługuje jeden obieg/skład w ciągu dnia,
/// przekazywany kolejno między maszynistami trzech zmian. Numer drużyny
/// (np. "I", "XXIII D23", "S-26") jest stały wg przyjętej numeracji — patrz
/// [defaultTeamIds] — a resztę pól wypełnia/zmienia instruktor w ciągu dnia.
class CrewTeam {
  final String id; // "I".."XXII", "XXIII D23".."XXV D25", "S-26".."S-36"

  /// Skrócony kod obiegu i pociągu wpisywany przez instruktora, np. "01082"
  /// = obieg 01, pociąg 082.
  final String obiegAndTrain;
  final ShiftAssignment shift1;
  final ShiftAssignment shift2;
  final ShiftAssignment shift3;

  const CrewTeam({
    required this.id,
    this.obiegAndTrain = '',
    this.shift1 = const ShiftAssignment(),
    this.shift2 = const ShiftAssignment(),
    this.shift3 = const ShiftAssignment(),
  });

  CrewTeam copyWith({
    String? obiegAndTrain,
    ShiftAssignment? shift1,
    ShiftAssignment? shift2,
    ShiftAssignment? shift3,
  }) => CrewTeam(
    id: id,
    obiegAndTrain: obiegAndTrain ?? this.obiegAndTrain,
    shift1: shift1 ?? this.shift1,
    shift2: shift2 ?? this.shift2,
    shift3: shift3 ?? this.shift3,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'obiegAndTrain': obiegAndTrain,
    'shift1': shift1.toMap(),
    'shift2': shift2.toMap(),
    'shift3': shift3.toMap(),
  };

  factory CrewTeam.fromMap(Map<String, dynamic> map) => CrewTeam(
    id: map['id'] as String? ?? '',
    obiegAndTrain: map['obiegAndTrain'] as String? ?? '',
    shift1: ShiftAssignment.fromMap(map['shift1'] as Map<String, dynamic>?),
    shift2: ShiftAssignment.fromMap(map['shift2'] as Map<String, dynamic>?),
    shift3: ShiftAssignment.fromMap(map['shift3'] as Map<String, dynamic>?),
  );
}

/// Standardowa numeracja drużyn, zgodna z papierową płachtą: najpierw
/// drużyna instruktorów danej linii (id = nazwa linii, np. "M1"), potem
/// I..XXV cyfrą rzymską — trzy ostatnie (XXIII, XXIV, XXV) mają doklejony
/// stary numer "dodatku" (D23/D24/D25), tak jak na papierze — a na końcu
/// S-26..S-36 (szczytowe; w okresie wakacyjnym pociągów szczytowych jest
/// mniej, więc numeracja kończy się wcześniej, na S-31).
List<String> defaultTeamIds({required String line, required bool wakacyjny}) {
  const roman = [
    'I', 'II', 'III', 'IV', 'V', 'VI', 'VII', 'VIII', 'IX', 'X', //
    'XI', 'XII', 'XIII', 'XIV', 'XV', 'XVI', 'XVII', 'XVIII', 'XIX', 'XX', //
    'XXI', 'XXII', //
  ];
  const combined = ['XXIII D23', 'XXIV D24', 'XXV D25'];
  final ids = <String>[line, ...roman, ...combined];
  final sEnd = wakacyjny ? 31 : 36;
  for (var n = 26; n <= sEnd; n++) {
    ids.add('S-$n');
  }
  return ids;
}

/// Zamienia numer drużyny zapisany cyfrą arabską — tak jak na miesięcznym
/// grafiku (np. "Linia 1 - Drużyna 19"), w odróżnieniu od płachty dnia,
/// która używa cyfr rzymskich — na identyfikator drużyny używany w reszcie
/// systemu (patrz [defaultTeamIds]: pozycja `n` na tej liście to zawsze
/// arabski numer `n`, bo indeks 0 to drużyna instruktorów). Zwraca null dla
/// numeru spoza znanego zakresu.
String? teamIdForArabicNumber(String line, int n, {bool wakacyjny = false}) {
  final ids = defaultTeamIds(line: line, wakacyjny: wakacyjny);
  if (n < 1 || n >= ids.length) return null;
  return ids[n];
}

const _romanTeamOrder = [
  'I', 'II', 'III', 'IV', 'V', 'VI', 'VII', 'VIII', 'IX', 'X', //
  'XI', 'XII', 'XIII', 'XIV', 'XV', 'XVI', 'XVII', 'XVIII', 'XIX', 'XX', //
  'XXI', 'XXII', 'XXIII D23', 'XXIV D24', 'XXV D25', //
];

// Mapa rangi po dokładnym dopasowaniu — obejmuje też same "XXIII"/"XXIV"/
// "XXV" bez doklejonego numeru dodatku (np. ręczny wpis albo starsze dane
// bez "D23"), żeby i tak trafiły w dobre miejsce, a nie na koniec listy.
final _teamRankMap = {
  for (var i = 0; i < _romanTeamOrder.length; i++) _romanTeamOrder[i]: i,
  'XXIII': 22,
  'XXIV': 23,
  'XXV': 24,
};

// "M1"/"M2" (numeracja linii) albo "MI"/"MII" (rzymska, tak jak bywa
// wypisane na papierowej płachcie — "M I") — ze spacją albo bez, wielkość
// liter bez znaczenia.
final _instructorTeamId = RegExp(r'^M\s*(\d+|I{1,2})$', caseSensitive: false);

/// Czy dany identyfikator drużyny to drużyna instruktorów danej linii (np.
/// "M1", "MI", "M I") — używane do sortowania na górę płachty i do
/// wyświetlania pełnej etykiety "Drużyna M1" zamiast samego "M1".
bool isInstructorTeamId(String id) => _instructorTeamId.hasMatch(id);

final _leadingDigits = RegExp(r'\d+');

int _teamSortRank(String id) {
  // Drużyna instruktorów (np. "M1") zawsze na górze płachty, tak jak na
  // papierowym wzorze.
  if (isInstructorTeamId(id)) return -1;
  final direct = _teamRankMap[id];
  if (direct != null) return direct;
  // Numer po literze bywa zapisany z myślnikiem ("S-26") albo bez ("S26",
  // starsze dane) — wyciągamy same cyfry, żeby oba warianty trafiły w to
  // samo miejsce.
  if (id.startsWith('D')) {
    final n = int.tryParse(_leadingDigits.firstMatch(id)?.group(0) ?? '');
    if (n != null) return 100 + n;
  }
  if (id.startsWith('S')) {
    final n = int.tryParse(_leadingDigits.firstMatch(id)?.group(0) ?? '');
    if (n != null) return 200 + n;
  }
  return 900;
}

/// Sortuje numery drużyn w przyjętej kolejności (I..XIII, D14..D25, S26..),
/// z nietypowymi/dodatkowymi numerami na końcu.
int compareTeamIds(String a, String b) =>
    _teamSortRank(a).compareTo(_teamSortRank(b));

/// Odwrotność [teamIdForArabicNumber] — numer drużyny cyfrą arabską (np.
/// "IV" -> 4, "XXV D25" -> 25, "S-26" -> 26). Używane przez reguły
/// automatycznego przydziału obiegów (dotyczą drużyn 1-13) oraz domyślny
/// przydział "obieg = numer drużyny". Zwraca null dla drużyny instruktorów
/// (np. "M1") albo nierozpoznanego id.
int? arabicNumberForTeamId(String id) {
  if (isInstructorTeamId(id)) return null;
  final direct = _teamRankMap[id];
  if (direct != null) return direct + 1;
  return int.tryParse(_leadingDigits.firstMatch(id)?.group(0) ?? '');
}

/// Płachta drużyn dla jednej linii i jednego dnia.
class CrewRoster {
  final String line;
  final String date; // yyyy-MM-dd
  final List<CrewTeam> teams;

  /// Zatwierdzenie płachty przez instruktora — po zatwierdzeniu zmiana
  /// numeru pociągu w którejkolwiek drużynie wymaga podania powodu (patrz
  /// DutyRosterScreen._updateTeam / DutyRosterTableScreen._saveAll) i trafia
  /// do [trainNumberChanges].
  final bool approved;
  final String? approvedByUid;
  final String? approvedByName;
  final DateTime? approvedAt;
  final List<TrainNumberChangeLogEntry> trainNumberChanges;

  CrewRoster({
    required this.line,
    required this.date,
    required this.teams,
    this.approved = false,
    this.approvedByUid,
    this.approvedByName,
    this.approvedAt,
    this.trainNumberChanges = const [],
  });

  /// Zachowuje zatwierdzenie/historię zmian przy każdym zapisie płachty —
  /// wszystkie miejsca edycji MUSZĄ przechodzić przez to (a nie budować
  /// CrewRoster(...) od zera), inaczej zwykła edycja drużyny cicho
  /// zdejmowałaby zatwierdzenie i kasowała historię zmian.
  CrewRoster copyWith({
    List<CrewTeam>? teams,
    bool? approved,
    String? approvedByUid,
    String? approvedByName,
    DateTime? approvedAt,
    List<TrainNumberChangeLogEntry>? trainNumberChanges,
  }) => CrewRoster(
    line: line,
    date: date,
    teams: teams ?? this.teams,
    approved: approved ?? this.approved,
    approvedByUid: approvedByUid ?? this.approvedByUid,
    approvedByName: approvedByName ?? this.approvedByName,
    approvedAt: approvedAt ?? this.approvedAt,
    trainNumberChanges: trainNumberChanges ?? this.trainNumberChanges,
  );

  Map<String, dynamic> toFirestore() => {
    'line': line,
    'date': date,
    'teams': teams.map((t) => t.toMap()).toList(),
    'approved': approved,
    if (approvedByUid != null) 'approvedByUid': approvedByUid,
    if (approvedByName != null) 'approvedByName': approvedByName,
    if (approvedAt != null) 'approvedAt': Timestamp.fromDate(approvedAt!),
    'trainNumberChanges': trainNumberChanges.map((c) => c.toMap()).toList(),
  };

  factory CrewRoster.fromFirestore(Map<String, dynamic> data) => CrewRoster(
    line: data['line'] as String,
    date: data['date'] as String,
    teams: ((data['teams'] as List?) ?? [])
        .map((t) => CrewTeam.fromMap(Map<String, dynamic>.from(t as Map)))
        .toList(),
    approved: data['approved'] as bool? ?? false,
    approvedByUid: data['approvedByUid'] as String?,
    approvedByName: data['approvedByName'] as String?,
    approvedAt: (data['approvedAt'] as Timestamp?)?.toDate(),
    trainNumberChanges: ((data['trainNumberChanges'] as List?) ?? [])
        .map(
          (c) => TrainNumberChangeLogEntry.fromMap(
            Map<String, dynamic>.from(c as Map),
          ),
        )
        .toList(),
  );

  static String docIdFor(String line, String date) => '${line}_$date';
}
