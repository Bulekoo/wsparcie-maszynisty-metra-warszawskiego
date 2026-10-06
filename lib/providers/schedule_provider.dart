import 'package:flutter/foundation.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/day_type.dart';
import '../models/metro_line.dart';
import '../models/train_run.dart';

class ScheduleProvider extends ChangeNotifier {
  /// [repository] wyłącznie do testów jednostkowych — produkcyjnie SQLite.
  ScheduleProvider({ScheduleRepository? repository}) : _repository = repository ?? ScheduleRepository();

  final ScheduleRepository _repository;

  // Liczniki żądań: wynik `await` liczy się tylko wtedy, gdy jest wciąż
  // NAJNOWSZYM żądaniem danego rodzaju. Bez tego wygrywało zapytanie, które
  // skończyło się ostatnie, a nie to, które wybrano ostatnie — getRunsForObieg
  // to N+1 zapytań (na web setki ms), więc szybka poprawka wyboru D14→D15
  // zostawiała `runsForObieg` z kursami D14 pod `selectedObiegNumber == D15`
  // i zegar punktualności potwierdzał odjazdy na rozkładzie innego obiegu.
  // Osobne liczniki, bo selectObieg nie może unieważniać trwającego
  // selectLine (jego lista obiegów wciąż ma nadejść), ale selectLine /
  // selectDayType MUSZĄ unieważniać trwające selectObieg (zerują wybór).
  int _obiegListRequest = 0;
  int _runsRequest = 0;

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
    final request = ++_obiegListRequest;
    ++_runsRequest;
    selectedLineId = lineId;
    selectedObiegNumber = null;
    runsForObieg = [];
    final names = await _repository.getStationNames(lineId);
    if (request != _obiegListRequest) return;
    stationNames = names;
    await _reloadObiegNumbers(request);
    if (request != _obiegListRequest) return;
    notifyListeners();
  }

  Future<void> selectDayType(DayType dayType) async {
    final request = ++_obiegListRequest;
    ++_runsRequest;
    selectedDayType = dayType;
    selectedObiegNumber = null;
    runsForObieg = [];
    await _reloadObiegNumbers(request);
    if (request != _obiegListRequest) return;
    notifyListeners();
  }

  Future<void> _reloadObiegNumbers(int request) async {
    final lineId = selectedLineId;
    if (lineId == null) return;
    final numbers = await _repository.getObiegNumbers(lineId, selectedDayType.code);
    if (request != _obiegListRequest) return;
    obiegNumbers = numbers;
  }

  Future<void> selectObieg(String obiegNumber) async {
    final lineId = selectedLineId;
    if (lineId == null) return;
    final request = ++_runsRequest;
    selectedObiegNumber = obiegNumber;
    final runs = await _repository.getRunsForObieg(lineId, selectedDayType.code, obiegNumber);
    if (request != _runsRequest) return;
    runsForObieg = runs;
    notifyListeners();
  }

  String stationName(String code) => stationNames[code] ?? code;
}
