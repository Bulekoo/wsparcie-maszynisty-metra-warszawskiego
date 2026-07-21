/// Jeden maszynista manewrowy przypisany do stacji, robiący przerwy innym
/// maszynistom (druga płachta).
class ReliefEntry {
  final String name;
  final String evidenceNumber;
  final String note; // np. godziny przerwy — pole opisowe, opcjonalne

  ReliefEntry({required this.name, this.evidenceNumber = '', this.note = ''});

  Map<String, dynamic> toMap() => {
        'name': name,
        'evidenceNumber': evidenceNumber,
        'note': note,
      };

  factory ReliefEntry.fromMap(Map<String, dynamic> map) => ReliefEntry(
        name: map['name'] as String? ?? '',
        evidenceNumber: map['evidenceNumber'] as String? ?? '',
        note: map['note'] as String? ?? '',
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

/// Płachta podziału stacji dla maszynistów manewrowych — dla jednej linii i
/// jednego dnia.
class ReliefRoster {
  final String line;
  final String date; // yyyy-MM-dd
  final List<ReliefStation> stations;

  ReliefRoster({required this.line, required this.date, required this.stations});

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
