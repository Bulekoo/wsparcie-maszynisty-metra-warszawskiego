class FleetModelGroup {
  final String id;
  final String label;
  final List<String> models;

  FleetModelGroup({required this.id, required this.label, required this.models});

  factory FleetModelGroup.fromMap(Map<String, dynamic> map) => FleetModelGroup(
        id: map['id'] as String,
        label: map['label'] as String,
        models: (map['models'] as List).cast<String>(),
      );

  /// Etykiety znane statycznie (bez wczytywania assets/fleet.json) — do
  /// wyświetlania na listach zgłoszeń, gdzie renderowanie jest synchroniczne.
  static const Map<String, String> knownLabels = {
    'ru_old': 'Rosyjskie starego typu',
    'alstom': 'Alstom Metropolis 98B',
    'ru_new': 'Rosyjskie nowego typu',
    'siemens': 'Siemens Inspiro',
    'skoda': 'Škoda Varsovia',
  };
}

class FleetTrain {
  final String number;
  final String modelGroup;
  final List<String> cars;

  /// Numery wagonów tego składu nie są jeszcze potwierdzone oficjalnym
  /// źródłem (patrz assets/fleet.json) — ekstrapolowane z widocznego wzorca.
  final bool unverified;

  FleetTrain({
    required this.number,
    required this.modelGroup,
    required this.cars,
    this.unverified = false,
  });

  factory FleetTrain.fromMap(Map<String, dynamic> map) => FleetTrain(
        number: map['number'] as String,
        modelGroup: map['modelGroup'] as String,
        cars: (map['cars'] as List).cast<String>(),
        unverified: map['unverified'] as bool? ?? false,
      );
}
