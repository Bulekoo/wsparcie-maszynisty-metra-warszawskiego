/// Jeden wpis w historii zmian numeru pociągu drużyny na ZATWIERDZONEJ
/// płachcie — dopisywany (nigdy nadpisywany), żeby było wiadomo kto, kiedy
/// i dlaczego zmienił numer po zatwierdzeniu (patrz CrewRoster.approved).
class TrainNumberChangeLogEntry {
  final String teamId;
  final String oldTrain;
  final String newTrain;
  final String reason;
  final String changedByUid;
  final String changedByName;
  final DateTime changedAt;

  const TrainNumberChangeLogEntry({
    required this.teamId,
    required this.oldTrain,
    required this.newTrain,
    required this.reason,
    required this.changedByUid,
    required this.changedByName,
    required this.changedAt,
  });

  Map<String, dynamic> toMap() => {
    'teamId': teamId,
    'oldTrain': oldTrain,
    'newTrain': newTrain,
    'reason': reason,
    'changedByUid': changedByUid,
    'changedByName': changedByName,
    'changedAt': changedAt.toIso8601String(),
  };

  factory TrainNumberChangeLogEntry.fromMap(Map<String, dynamic> map) =>
      TrainNumberChangeLogEntry(
        teamId: map['teamId'] as String? ?? '',
        oldTrain: map['oldTrain'] as String? ?? '',
        newTrain: map['newTrain'] as String? ?? '',
        reason: map['reason'] as String? ?? '',
        changedByUid: map['changedByUid'] as String? ?? '',
        changedByName: map['changedByName'] as String? ?? '',
        changedAt:
            DateTime.tryParse(map['changedAt'] as String? ?? '') ??
            DateTime.now(),
      );
}
