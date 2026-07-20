import 'stop_time.dart';

class TrainRun {
  final int? id;
  final int lineId;
  final String runNumber;
  final String direction;
  final List<StopTime> stopTimes;

  TrainRun({
    this.id,
    required this.lineId,
    required this.runNumber,
    required this.direction,
    this.stopTimes = const [],
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'lineId': lineId,
        'runNumber': runNumber,
        'direction': direction,
      };

  factory TrainRun.fromMap(Map<String, dynamic> map) => TrainRun(
        id: map['id'] as int?,
        lineId: map['lineId'] as int,
        runNumber: map['runNumber'] as String,
        direction: map['direction'] as String,
      );

  TrainRun copyWith({List<StopTime>? stopTimes}) => TrainRun(
        id: id,
        lineId: lineId,
        runNumber: runNumber,
        direction: direction,
        stopTimes: stopTimes ?? this.stopTimes,
      );
}
