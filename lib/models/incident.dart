enum IncidentCategory { technical, event, passenger, other }

enum IncidentSeverity { low, medium, high }

extension IncidentCategoryLabel on IncidentCategory {
  String get label {
    switch (this) {
      case IncidentCategory.technical:
        return 'Usterka techniczna';
      case IncidentCategory.event:
        return 'Zdarzenie na trasie';
      case IncidentCategory.passenger:
        return 'Zdarzenie z pasażerem';
      case IncidentCategory.other:
        return 'Inne';
    }
  }
}

extension IncidentSeverityLabel on IncidentSeverity {
  String get label {
    switch (this) {
      case IncidentSeverity.low:
        return 'Niski';
      case IncidentSeverity.medium:
        return 'Średni';
      case IncidentSeverity.high:
        return 'Wysoki';
    }
  }
}

class Incident {
  final int? id;
  final DateTime timestamp;
  final IncidentCategory category;
  final IncidentSeverity severity;
  final String location;
  final String description;
  final bool synced;
  final String? shiftId;

  /// Wypełnione tylko dla zgłoszeń wczytanych ze współdzielonej bazy
  /// (widok instruktora/administratora) — nieużywane w lokalnym SQLite.
  final String? reporterId;
  final String? reporterName;

  Incident({
    this.id,
    required this.timestamp,
    required this.category,
    required this.severity,
    required this.location,
    required this.description,
    this.synced = false,
    this.shiftId,
    this.reporterId,
    this.reporterName,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'timestamp': timestamp.toIso8601String(),
        'category': category.name,
        'severity': severity.name,
        'location': location,
        'description': description,
        'synced': synced ? 1 : 0,
        'shiftId': shiftId,
      };

  factory Incident.fromMap(Map<String, dynamic> map) => Incident(
        id: map['id'] as int?,
        timestamp: DateTime.parse(map['timestamp'] as String),
        category: IncidentCategory.values.byName(map['category'] as String),
        severity: IncidentSeverity.values.byName(map['severity'] as String),
        location: map['location'] as String,
        description: map['description'] as String,
        synced: (map['synced'] as int) == 1,
        shiftId: map['shiftId'] as String?,
      );

  Map<String, dynamic> toFirestore({required String reporterId, required String reporterName}) => {
        'reporterId': reporterId,
        'reporterName': reporterName,
        'timestamp': timestamp.toIso8601String(),
        'category': category.name,
        'severity': severity.name,
        'location': location,
        'description': description,
      };

  factory Incident.fromFirestore(Map<String, dynamic> data) => Incident(
        timestamp: DateTime.parse(data['timestamp'] as String),
        category: IncidentCategory.values.byName(data['category'] as String),
        severity: IncidentSeverity.values.byName(data['severity'] as String),
        location: data['location'] as String,
        description: data['description'] as String,
        synced: true,
        reporterId: data['reporterId'] as String?,
        reporterName: data['reporterName'] as String?,
      );
}
