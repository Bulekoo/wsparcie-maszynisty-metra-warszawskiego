class StopTime {
  final int? id;
  final int runId;
  final int sequence;
  final String stationCode;
  final int? scheduledSeconds; // sekundy od północy; null gdy dostępna jest tylko notatka
  final String? note;
  final bool estimated; // true = czas interpolowany z rozkładu nocnego, nie oficjalny punkt kontrolny

  StopTime({
    this.id,
    required this.runId,
    required this.sequence,
    required this.stationCode,
    this.scheduledSeconds,
    this.note,
    this.estimated = false,
  });

  String? get scheduledLabel {
    final s = scheduledSeconds;
    if (s == null) return null;
    final h = s ~/ 3600 % 24;
    final m = (s ~/ 60) % 60;
    final sec = s % 60;
    final label = '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
    return estimated ? '~$label' : label;
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'runId': runId,
        'sequence': sequence,
        'stationCode': stationCode,
        'scheduledSeconds': scheduledSeconds,
        'note': note,
        'estimated': estimated ? 1 : 0,
      };

  factory StopTime.fromMap(Map<String, dynamic> map) => StopTime(
        id: map['id'] as int?,
        runId: map['runId'] as int,
        sequence: map['sequence'] as int,
        stationCode: map['stationCode'] as String,
        scheduledSeconds: map['scheduledSeconds'] as int?,
        note: map['note'] as String?,
        estimated: (map['estimated'] as int? ?? 0) == 1,
      );
}
