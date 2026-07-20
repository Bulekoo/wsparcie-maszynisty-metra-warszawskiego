class StopTime {
  final int? id;
  final int runId;
  final int sequence;
  final String stationCode;
  final int? scheduledSeconds; // sekundy od północy; null gdy dostępna jest tylko notatka
  final String? note;

  StopTime({
    this.id,
    required this.runId,
    required this.sequence,
    required this.stationCode,
    this.scheduledSeconds,
    this.note,
  });

  String? get scheduledLabel {
    final s = scheduledSeconds;
    if (s == null) return null;
    final h = s ~/ 3600 % 24;
    final m = (s ~/ 60) % 60;
    final sec = s % 60;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'runId': runId,
        'sequence': sequence,
        'stationCode': stationCode,
        'scheduledSeconds': scheduledSeconds,
        'note': note,
      };

  factory StopTime.fromMap(Map<String, dynamic> map) => StopTime(
        id: map['id'] as int?,
        runId: map['runId'] as int,
        sequence: map['sequence'] as int,
        stationCode: map['stationCode'] as String,
        scheduledSeconds: map['scheduledSeconds'] as int?,
        note: map['note'] as String?,
      );
}
