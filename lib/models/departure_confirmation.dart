class DepartureConfirmation {
  final int? id;
  final int runId;
  final int stopSequence;
  final String confirmationDate; // yyyy-MM-dd
  final int actualSeconds;
  final int deltaSeconds; // dodatnie = opóźnienie, ujemne = wyprzedzenie

  DepartureConfirmation({
    this.id,
    required this.runId,
    required this.stopSequence,
    required this.confirmationDate,
    required this.actualSeconds,
    required this.deltaSeconds,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'runId': runId,
        'stopSequence': stopSequence,
        'confirmationDate': confirmationDate,
        'actualSeconds': actualSeconds,
        'deltaSeconds': deltaSeconds,
      };

  factory DepartureConfirmation.fromMap(Map<String, dynamic> map) => DepartureConfirmation(
        id: map['id'] as int?,
        runId: map['runId'] as int,
        stopSequence: map['stopSequence'] as int,
        confirmationDate: map['confirmationDate'] as String,
        actualSeconds: map['actualSeconds'] as int,
        deltaSeconds: map['deltaSeconds'] as int,
      );
}
