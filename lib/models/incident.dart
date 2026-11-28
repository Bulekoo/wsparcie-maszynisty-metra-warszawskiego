import 'package:flutter/material.dart';

/// `event`/`other` nie są już wybieralne w formularzu (patrz [ReportKind])
/// — zostają w enumie WYŁĄCZNIE dla poprawnego odczytu starszych zgłoszeń
/// (Incident.fromMap/fromFirestore używają IncidentCategory.values.byName,
/// więc usunięcie wartości rzucałoby wyjątkiem przy odczycie starych
/// danych).
enum IncidentCategory { technical, infrastructure, event, passenger, other }

enum IncidentSeverity { low, medium, high }

/// Cztery zgłoszenia do wyboru w formularzu — jedna lista, zamiast osobnej
/// kategorii i osobnego przełącznika "dotyczy taboru" jak wcześniej.
/// [speedRestriction] NIE mapuje się na [IncidentCategory] — to osobny byt
/// (LineSpeedRestriction), z własnym obiegiem zatwierdzania.
enum ReportKind {
  rollingStockFault,
  lineFault,
  speedRestriction,
  passengerAccident,
}

extension ReportKindLabel on ReportKind {
  String get label {
    switch (this) {
      case ReportKind.rollingStockFault:
        return 'Usterka taboru';
      case ReportKind.lineFault:
        return 'Usterka na linii';
      case ReportKind.speedRestriction:
        return 'Ograniczenia czasowe na linii';
      case ReportKind.passengerAccident:
        return 'Wypadek z pasażerem';
    }
  }
}

extension IncidentCategoryLabel on IncidentCategory {
  String get label {
    switch (this) {
      case IncidentCategory.technical:
        return 'Usterka taboru';
      case IncidentCategory.infrastructure:
        return 'Usterka na linii';
      case IncidentCategory.event:
        return 'Zdarzenie na trasie';
      case IncidentCategory.passenger:
        return 'Wypadek z pasażerem';
      case IncidentCategory.other:
        return 'Inne';
    }
  }

  IconData get icon {
    switch (this) {
      case IncidentCategory.technical:
        return Icons.build;
      case IncidentCategory.infrastructure:
        return Icons.construction;
      case IncidentCategory.event:
        return Icons.warning_amber;
      case IncidentCategory.passenger:
        return Icons.person;
      case IncidentCategory.other:
        return Icons.info;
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

  /// Czy zgłoszenie dotyczy konkretnego składu (a nie np. infrastruktury).
  /// Gdy true, poniższe pola opisują który skład, ewentualnie które
  /// konkretne wagony (numery z tego składu) i jaka kategoria usterki
  /// (dla taboru z diagnostyką pokładową — Inspiro/Škoda).
  final bool isRollingStockFault;
  final String? trainModelGroup;
  final String? trainNumber;
  final List<String> affectedCars;
  final String? faultCode;

  /// Wypełnione tylko dla zgłoszeń wczytanych ze współdzielonej bazy
  /// (przegląd cudzych zgłoszeń, uprawnienie reviewReports, i książki
  /// pokładowe) — nieużywane w lokalnym SQLite.
  final String? reporterId;
  final String? reporterName;

  /// Wpis "usunięcie usterki" w książce pokładowej (patrz
  /// RollingStockLogbooksScreen) zamiast zgłoszenia nowej usterki —
  /// [resolvesIncidentId] wskazuje, którego zgłoszenia (po jego
  /// [firestoreId]) dotyczy.
  final bool isResolution;
  final String? resolvesIncidentId;

  /// Id dokumentu w Firestore — wypełnione tylko dla zgłoszeń wczytanych ze
  /// współdzielonej bazy, potrzebne żeby wpis "usunięcie usterki" mógł się
  /// do takiego zgłoszenia odnieść.
  final String? firestoreId;

  Incident({
    this.id,
    required this.timestamp,
    required this.category,
    required this.severity,
    required this.location,
    required this.description,
    this.synced = false,
    this.shiftId,
    this.isRollingStockFault = false,
    this.trainModelGroup,
    this.trainNumber,
    this.affectedCars = const [],
    this.faultCode,
    this.reporterId,
    this.reporterName,
    this.isResolution = false,
    this.resolvesIncidentId,
    this.firestoreId,
  });

  /// Tylko pola, które faktycznie oferujemy do edycji po zapisaniu zgłoszenia
  /// (patrz [IncidentListScreen]/[InstructorReportsScreen]) — lokalizacja,
  /// rodzaj, skład i wagony to fakty ustalone w momencie zgłoszenia (rodzaj w
  /// szczególności koreluje z [isRollingStockFault] i polami składu — zmiana
  /// go osobno zostawiłaby niespójny stan), nie edytujemy ich retroaktywnie
  /// — przy pomyłce prościej usunąć zgłoszenie i zgłosić ponownie.
  Incident copyWithEdits({
    IncidentSeverity? severity,
    String? description,
  }) => Incident(
    id: id,
    timestamp: timestamp,
    category: category,
    severity: severity ?? this.severity,
    location: location,
    description: description ?? this.description,
    synced: synced,
    shiftId: shiftId,
    isRollingStockFault: isRollingStockFault,
    trainModelGroup: trainModelGroup,
    trainNumber: trainNumber,
    affectedCars: affectedCars,
    faultCode: faultCode,
    reporterId: reporterId,
    reporterName: reporterName,
    isResolution: isResolution,
    resolvesIncidentId: resolvesIncidentId,
    firestoreId: firestoreId,
  );

  /// Ten sam wpis po zapisie lokalnym i/lub udanym wypchnięciu do Firestore
  /// — dokleja nadane id, bez ruszania treści zgłoszenia. Potrzebne tam,
  /// gdzie ekran trzyma świeżo dodany obiekt w pamięci (książka pokładowa),
  /// bo wpis "usunięto" odnosi się do usterki właśnie po [firestoreId].
  Incident copyWithSyncState({int? id, String? firestoreId, bool? synced}) => Incident(
    id: id ?? this.id,
    timestamp: timestamp,
    category: category,
    severity: severity,
    location: location,
    description: description,
    synced: synced ?? this.synced,
    shiftId: shiftId,
    isRollingStockFault: isRollingStockFault,
    trainModelGroup: trainModelGroup,
    trainNumber: trainNumber,
    affectedCars: affectedCars,
    faultCode: faultCode,
    reporterId: reporterId,
    reporterName: reporterName,
    isResolution: isResolution,
    resolvesIncidentId: resolvesIncidentId,
    firestoreId: firestoreId ?? this.firestoreId,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'timestamp': timestamp.toIso8601String(),
    'category': category.name,
    'severity': severity.name,
    'location': location,
    'description': description,
    'synced': synced ? 1 : 0,
    'shiftId': shiftId,
    'isRollingStockFault': isRollingStockFault ? 1 : 0,
    'trainModelGroup': trainModelGroup,
    'trainNumber': trainNumber,
    'affectedCars': affectedCars.join(','),
    'faultCode': faultCode,
    'isResolution': isResolution ? 1 : 0,
    'resolvesIncidentId': resolvesIncidentId,
    'firestoreId': firestoreId,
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
    isRollingStockFault: (map['isRollingStockFault'] as int? ?? 0) == 1,
    trainModelGroup: map['trainModelGroup'] as String?,
    trainNumber: map['trainNumber'] as String?,
    affectedCars: ((map['affectedCars'] as String?) ?? '')
        .split(',')
        .where((c) => c.isNotEmpty)
        .toList(),
    faultCode: map['faultCode'] as String?,
    isResolution: (map['isResolution'] as int? ?? 0) == 1,
    resolvesIncidentId: map['resolvesIncidentId'] as String?,
    firestoreId: map['firestoreId'] as String?,
  );

  Map<String, dynamic> toFirestore({
    required String reporterId,
    required String reporterName,
  }) => {
    'reporterId': reporterId,
    'reporterName': reporterName,
    'timestamp': timestamp.toIso8601String(),
    'category': category.name,
    'severity': severity.name,
    'location': location,
    'description': description,
    'isRollingStockFault': isRollingStockFault,
    'trainModelGroup': trainModelGroup,
    'trainNumber': trainNumber,
    'affectedCars': affectedCars,
    'faultCode': faultCode,
    'isResolution': isResolution,
    'resolvesIncidentId': resolvesIncidentId,
  };

  factory Incident.fromFirestore(
    Map<String, dynamic> data, {
    String? firestoreId,
  }) => Incident(
    timestamp: DateTime.parse(data['timestamp'] as String),
    category: IncidentCategory.values.byName(data['category'] as String),
    severity: IncidentSeverity.values.byName(data['severity'] as String),
    location: data['location'] as String,
    description: data['description'] as String,
    synced: true,
    isRollingStockFault: data['isRollingStockFault'] as bool? ?? false,
    trainModelGroup: data['trainModelGroup'] as String?,
    trainNumber: data['trainNumber'] as String?,
    affectedCars: ((data['affectedCars'] as List?)?.cast<String>()) ?? const [],
    faultCode: data['faultCode'] as String?,
    reporterId: data['reporterId'] as String?,
    reporterName: data['reporterName'] as String?,
    isResolution: data['isResolution'] as bool? ?? false,
    resolvesIncidentId: data['resolvesIncidentId'] as String?,
    firestoreId: firestoreId,
  );
}
