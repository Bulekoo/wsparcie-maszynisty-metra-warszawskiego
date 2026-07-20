class Station {
  final int? id;
  final int lineId;
  final String code;
  final String name;
  final int sequence;

  Station({
    this.id,
    required this.lineId,
    required this.code,
    required this.name,
    required this.sequence,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'lineId': lineId,
        'code': code,
        'name': name,
        'sequence': sequence,
      };

  factory Station.fromMap(Map<String, dynamic> map) => Station(
        id: map['id'] as int?,
        lineId: map['lineId'] as int,
        code: map['code'] as String,
        name: map['name'] as String,
        sequence: map['sequence'] as int,
      );
}
