import 'roster_strike.dart';

/// Jeden maszynista manewrowy przypisany do stacji, robiący przerwy innym
/// maszynistom (druga płachta) — tak jak drużyny, stacje też mają 3 zmiany.
class ReliefEntry {
  final String name;
  final String evidenceNumber;
  final String note; // np. godziny przerwy — pole opisowe, opcjonalne
  final int shift; // 1, 2 albo 3

  /// Skreślenie TEJ osoby (np. urlop na żądanie) — zostaje widoczna na
  /// płachcie (mniejszą czcionką, wyszarzona), zwykle obok NOWEGO wpisu z
  /// zastępstwem (patrz [RosterStrike]).
  final RosterStrike? strike;

  ReliefEntry({
    required this.name,
    this.evidenceNumber = '',
    this.note = '',
    this.shift = 1,
    this.strike,
  });

  // Równość po wartości, nie po referencji: ekran płachty lokalizuje
  // edytowany/usuwany wpis przez indexOf/remove na liście z AKTUALNEGO
  // snapshotu Firestore, a każdy snapshot buduje nowe obiekty — bez tego
  // edycja otwarta w chwili cudzego zapisu dopisywała duplikat, a usunięcie
  // było cichym no-opem (patrz DutyRosterScreen._editReliefEntry).
  @override
  bool operator ==(Object other) =>
      other is ReliefEntry &&
      other.name == name &&
      other.evidenceNumber == evidenceNumber &&
      other.note == note &&
      other.shift == shift &&
      other.strike == strike;

  @override
  int get hashCode => Object.hash(name, evidenceNumber, note, shift, strike);

  ReliefEntry copyWith({RosterStrike? Function()? strike}) => ReliefEntry(
    name: name,
    evidenceNumber: evidenceNumber,
    note: note,
    shift: shift,
    strike: strike != null ? strike() : this.strike,
  );

  Map<String, dynamic> toMap() => {
    'name': name,
    'evidenceNumber': evidenceNumber,
    'note': note,
    'shift': shift,
    if (strike != null) 'strike': strike!.toMap(),
  };

  factory ReliefEntry.fromMap(Map<String, dynamic> map) => ReliefEntry(
    name: map['name'] as String? ?? '',
    evidenceNumber: map['evidenceNumber'] as String? ?? '',
    note: map['note'] as String? ?? '',
    shift: map['shift'] as int? ?? 1,
    strike: RosterStrike.fromMap(map['strike'] as Map<String, dynamic>?),
  );
}

/// Jedna stacja na drugiej płachcie, z listą przypisanych do niej maszynistów
/// manewrowych.
class ReliefStation {
  final String name;
  final List<ReliefEntry> entries;

  ReliefStation({required this.name, required this.entries});

  Map<String, dynamic> toMap() => {
    'name': name,
    'entries': entries.map((e) => e.toMap()).toList(),
  };

  factory ReliefStation.fromMap(Map<String, dynamic> map) => ReliefStation(
    name: map['name'] as String? ?? '',
    entries: ((map['entries'] as List?) ?? [])
        .map((e) => ReliefEntry.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList(),
  );
}

/// Standardowe stacje manewrowe dla danej linii — stały układ, ustalony z
/// instruktorem.
List<String> defaultStationNames({required String line}) {
  switch (line) {
    case 'M1':
      return const ['A1', 'A7', 'A11', 'A18', 'A23'];
    case 'M2':
      return const ['C21', 'C18', 'C15', 'C14', 'C9', 'C6', 'C4'];
    default:
      return const [];
  }
}

/// Płachta podziału stacji dla maszynistów manewrowych — dla jednej linii i
/// jednego dnia.
class ReliefRoster {
  final String line;
  final String date; // yyyy-MM-dd
  final List<ReliefStation> stations;

  ReliefRoster({
    required this.line,
    required this.date,
    required this.stations,
  });

  Map<String, dynamic> toFirestore() => {
    'line': line,
    'date': date,
    'stations': stations.map((s) => s.toMap()).toList(),
  };

  factory ReliefRoster.fromFirestore(Map<String, dynamic> data) => ReliefRoster(
    line: data['line'] as String,
    date: data['date'] as String,
    stations: ((data['stations'] as List?) ?? [])
        .map((s) => ReliefStation.fromMap(Map<String, dynamic>.from(s as Map)))
        .toList(),
  );

  static String docIdFor(String line, String date) => '${line}_$date';
}
