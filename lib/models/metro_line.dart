class MetroLine {
  final int? id;
  final String name;
  final String colorHex;

  MetroLine({this.id, required this.name, required this.colorHex});

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'colorHex': colorHex,
      };

  factory MetroLine.fromMap(Map<String, dynamic> map) => MetroLine(
        id: map['id'] as int?,
        name: map['name'] as String,
        colorHex: map['colorHex'] as String,
      );
}
