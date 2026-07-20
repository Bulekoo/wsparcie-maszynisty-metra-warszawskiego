import 'package:flutter/foundation.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/metro_line.dart';
import '../models/train_run.dart';

class ScheduleProvider extends ChangeNotifier {
  final _repository = ScheduleRepository();

  List<MetroLine> lines = [];
  List<TrainRun> runsForSelectedLine = [];
  TrainRun? selectedRun;
  bool isLoading = false;

  Future<void> loadLines() async {
    isLoading = true;
    notifyListeners();
    lines = await _repository.getLines();
    isLoading = false;
    notifyListeners();
  }

  Future<void> selectLine(int lineId) async {
    runsForSelectedLine = await _repository.getRunsForLine(lineId);
    selectedRun = null;
    notifyListeners();
  }

  Future<void> selectRun(int runId) async {
    selectedRun = await _repository.getRunWithStops(runId);
    notifyListeners();
  }

  Future<List<TrainRun>> runsForLine(int lineId) => _repository.getRunsForLine(lineId);
}
