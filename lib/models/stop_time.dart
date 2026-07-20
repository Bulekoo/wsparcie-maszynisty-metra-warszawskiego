class StopTime {
  final int? id;
  final int runId;
  final int sequence;
  final String stopName;
  final int scheduledMinutes; // minuty od północy

  StopTime({
    this.id,
    required this.runId,
    required this.sequence,
    required this.stopName,
    required this.scheduledMinutes,
  });

  String get scheduledLabel {
    final h = scheduledMinutes ~/ 60 % 24;
    final m = scheduledMinutes % 60;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'runId': runId,
        'sequence': sequence,
        'stopName': stopName,
        'scheduledMinutes': scheduledMinutes,
      };

  factory StopTime.fromMap(Map<String, dynamic> map) => StopTime(
        id: map['id'] as int?,
        runId: map['runId'] as int,
        sequence: map['sequence'] as int,
        stopName: map['stopName'] as String,
        scheduledMinutes: map['scheduledMinutes'] as int,
      );
}
