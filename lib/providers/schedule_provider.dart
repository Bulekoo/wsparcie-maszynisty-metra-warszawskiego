import 'package:flutter/foundation.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/day_type.dart';
import '../models/metro_line.dart';
import '../models/train_run.dart';

class ScheduleProvider extends ChangeNotifier {
  final _repository = ScheduleRepository();

  List<MetroLine> lines = [];
  Map<String, String> stationNames = {}; // code -> nazwa, dla wybranej linii
  List<ObiegSummary> obiegNumbers = [];
  List<TrainRun> runsForObieg = [];
  bool isLoading = false;

  int? selectedLineId;
  DayType selectedDayType = DayTypeCode.fromServiceDay(DateTime.now());
  String? selectedObiegNumber;

  Future<void> loadLines() async {
    isLoading = true;
    notifyListeners();
    lines = await _repository.getLines();
    isLoading = false;
    notifyListeners();
  }

  Future<void> selectLine(int lineId) async {
    selectedLineId = lineId;
    selectedObiegNumber = null;
    runsForObieg = [];
    stationNames = await _repository.getStationNames(lineId);
    await _reloadObiegNumbers();
    notifyListeners();
  }

  Future<void> selectDayType(DayType dayType) async {
    selectedDayType = dayType;
    selectedObiegNumber = null;
    runsForObieg = [];
    await _reloadObiegNumbers();
    notifyListeners();
  }

  Future<void> _reloadObiegNumbers() async {
    final lineId = selectedLineId;
    if (lineId == null) return;
    obiegNumbers = await _repository.getObiegNumbers(lineId, selectedDayType.code);
  }

  Future<void> selectObieg(String obiegNumber) async {
    final lineId = selectedLineId;
    if (lineId == null) return;
    selectedObiegNumber = obiegNumber;
    runsForObieg = await _repository.getRunsForObieg(lineId, selectedDayType.code, obiegNumber);
    notifyListeners();
  }

  String stationName(String code) => stationNames[code] ?? code;
}
