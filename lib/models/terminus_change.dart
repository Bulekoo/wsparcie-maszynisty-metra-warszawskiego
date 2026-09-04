/// Co dokładnie dzieje się na krańcu linii przy przejściu do następnego
/// kursu tego samego obiegu — wybierane przez maszynistę w
/// [PunctualityClockScreen], bo sam czas nie wystarcza, żeby to odróżnić
/// (patrz [PendingTerminusChange]).
enum TerminusChangeOption { cabOnly, cabAndSiding }

extension TerminusChangeOptionLabel on TerminusChangeOption {
  String get label => switch (this) {
        TerminusChangeOption.cabOnly => 'Tylko zmiana kabiny',
        TerminusChangeOption.cabAndSiding => 'Zmiana kabiny i wjazd na inny tor (po odstawieniu)',
      };
}

/// Trwały (przetrwa restart appki — ten sam powód co [ActiveBreak]) zapis
/// "jestem w trakcie zmiany kabiny na krańcu, zablokuj potwierdzenie i
/// auto-wykrywanie, dopóki sam nie powiem że jestem gotowy" — patrz
/// PunctualityClockScreen._isBlockedByTerminusChange. Celowo BEZ żadnego
/// ETA/auto-odblokowania po czasie: to właśnie ten problem miało rozwiązać
/// (sam czas nie wystarczy, żeby wiedzieć czy maszynista już jest gotowy).
class PendingTerminusChange {
  final String shiftId;
  final int lineId;
  final String dayType;
  final String obiegNumber;
  final int? runId;
  final int stopSequence;
  final TerminusChangeOption option;
  final DateTime startedAt;

  const PendingTerminusChange({
    required this.shiftId,
    required this.lineId,
    required this.dayType,
    required this.obiegNumber,
    required this.runId,
    required this.stopSequence,
    required this.option,
    required this.startedAt,
  });

  Map<String, dynamic> toMap() => {
        'shiftId': shiftId,
        'lineId': lineId,
        'dayType': dayType,
        'obiegNumber': obiegNumber,
        'runId': runId,
        'stopSequence': stopSequence,
        'option': option.name,
        'startedAt': startedAt.toIso8601String(),
      };

  factory PendingTerminusChange.fromMap(Map<String, dynamic> map) => PendingTerminusChange(
        shiftId: map['shiftId'] as String,
        lineId: map['lineId'] as int,
        dayType: map['dayType'] as String,
        obiegNumber: map['obiegNumber'] as String,
        runId: map['runId'] as int?,
        stopSequence: map['stopSequence'] as int,
        option: TerminusChangeOption.values.byName(map['option'] as String),
        startedAt: DateTime.parse(map['startedAt'] as String),
      );
}
