import 'stop_time.dart';

class TrainRun {
  final int? id;
  final int lineId;
  final String dayType;
  final String obiegNumber;
  final bool isNight;
  final String? direction;
  final int? startSeconds;
  final List<StopTime> stopTimes;

  TrainRun({
    this.id,
    required this.lineId,
    required this.dayType,
    required this.obiegNumber,
    this.isNight = false,
    this.direction,
    this.startSeconds,
    this.stopTimes = const [],
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'lineId': lineId,
        'dayType': dayType,
        'obiegNumber': obiegNumber,
        'isNight': isNight ? 1 : 0,
        'direction': direction,
        'startSeconds': startSeconds,
      };

  factory TrainRun.fromMap(Map<String, dynamic> map) => TrainRun(
        id: map['id'] as int?,
        lineId: map['lineId'] as int,
        dayType: map['dayType'] as String,
        obiegNumber: map['obiegNumber'] as String,
        isNight: (map['isNight'] as int) == 1,
        direction: map['direction'] as String?,
        startSeconds: map['startSeconds'] as int?,
      );

  TrainRun copyWith({List<StopTime>? stopTimes}) => TrainRun(
        id: id,
        lineId: lineId,
        dayType: dayType,
        obiegNumber: obiegNumber,
        isNight: isNight,
        direction: direction,
        startSeconds: startSeconds,
        stopTimes: stopTimes ?? this.stopTimes,
      );
}
