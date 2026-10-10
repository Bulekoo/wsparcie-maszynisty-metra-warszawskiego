import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/data/repositories/schedule_repository.dart';
import 'package:maszynista_metra/models/day_type.dart';
import 'package:maszynista_metra/models/train_run.dart';
import 'package:maszynista_metra/providers/schedule_provider.dart';

/// Repozytorium, w którym każde zapytanie kończy się dopiero, gdy test
/// dopełni jego Completer — pozwala wymusić dowolną kolejność odpowiedzi.
/// Completery tworzone leniwie z obu stron (test może sięgnąć po nie zanim
/// provider dojdzie do danego zapytania — przed nim bywa inny `await`).
class _ControlledRepository extends ScheduleRepository {
  final Map<String, Completer<List<ObiegSummary>>> _obiegLists = {};
  final Map<String, Completer<List<TrainRun>>> _runs = {};

  Completer<List<ObiegSummary>> obiegList(int lineId, DayType dayType) =>
      _obiegLists.putIfAbsent('$lineId/${dayType.code}', Completer.new);

  Completer<List<TrainRun>> runs(String obiegNumber) => _runs.putIfAbsent(obiegNumber, Completer.new);

  @override
  Future<Map<String, String>> getStationNames(int lineId) async => {};

  @override
  Future<List<ObiegSummary>> getObiegNumbers(int lineId, String dayType) =>
      _obiegLists.putIfAbsent('$lineId/$dayType', Completer.new).future;

  @override
  Future<List<TrainRun>> getRunsForObieg(int lineId, String dayType, String obiegNumber) =>
      runs(obiegNumber).future;
}

TrainRun _run(String obieg) => TrainRun(lineId: 1, dayType: 'powszedni', obiegNumber: obieg);

ObiegSummary _obieg(String number) => ObiegSummary(obiegNumber: number, hasNight: false);

void main() {
  test('selectObieg: ostatnio WYBRANY obieg wygrywa, nawet gdy jego zapytanie kończy się pierwsze', () async {
    // Regresja: instruktor wybiera D14, po chwili poprawia na D15; zapytanie
    // D15 (szybsze) wraca pierwsze, potem D14 — dawniej runsForObieg
    // zostawało z kursami D14 pod selectedObiegNumber == D15.
    final repo = _ControlledRepository();
    final provider = ScheduleProvider(repository: repo);
    final dayType = provider.selectedDayType;

    repo.obiegList(1, dayType).complete([_obieg('D14'), _obieg('D15')]);
    await provider.selectLine(1);

    final d14 = provider.selectObieg('D14');
    final d15 = provider.selectObieg('D15');
    repo.runs('D15').complete([_run('D15')]);
    repo.runs('D14').complete([_run('D14')]);
    await Future.wait([d14, d15]);

    expect(provider.selectedObiegNumber, 'D15');
    expect(provider.runsForObieg.map((r) => r.obiegNumber), ['D15']);
  });

  test('selectLine: lista obiegów należy do ostatnio wybranej linii, nie do tej, której odpowiedź przyszła ostatnia', () async {
    final repo = _ControlledRepository();
    final provider = ScheduleProvider(repository: repo);
    final dayType = provider.selectedDayType;

    final m1 = provider.selectLine(1);
    final m2 = provider.selectLine(2);
    repo.obiegList(2, dayType).complete([_obieg('1'), _obieg('2')]);
    repo.obiegList(1, dayType).complete([_obieg('D14')]);
    await Future.wait([m1, m2]);

    expect(provider.selectedLineId, 2);
    expect(provider.obiegNumbers.map((o) => o.obiegNumber), ['1', '2']);
  });

  test('selectLine unieważnia trwające selectObieg — kursy starej linii nie wracają po zmianie linii', () async {
    final repo = _ControlledRepository();
    final provider = ScheduleProvider(repository: repo);
    final dayType = provider.selectedDayType;

    repo.obiegList(1, dayType).complete([_obieg('D14')]);
    await provider.selectLine(1);

    final obieg = provider.selectObieg('D14');
    repo.obiegList(2, dayType).complete([_obieg('1')]);
    await provider.selectLine(2);
    repo.runs('D14').complete([_run('D14')]);
    await obieg;

    expect(provider.selectedLineId, 2);
    expect(provider.selectedObiegNumber, isNull);
    expect(provider.runsForObieg, isEmpty);
  });

  test('selectDayType: ostatnio wybrany typ dnia wygrywa', () async {
    final repo = _ControlledRepository();
    final provider = ScheduleProvider(repository: repo);

    // Domyślny typ dnia providera to DZISIEJSZA doba rozkładowa — w weekend
    // byłby to sobota/niedziela, czyli jeden z dwóch typów ścigających się
    // niżej, i completer dla niego byłby domykany dwa razy ("Future already
    // completed"). Test ma być niezależny od dnia uruchomienia.
    provider.selectedDayType = DayType.powszedni;
    repo.obiegList(1, DayType.powszedni).complete([_obieg('D14')]);
    await provider.selectLine(1);

    final saturday = provider.selectDayType(DayType.sobota);
    final sunday = provider.selectDayType(DayType.niedziela);
    repo.obiegList(1, DayType.niedziela).complete([_obieg('S1')]);
    repo.obiegList(1, DayType.sobota).complete([_obieg('D20')]);
    await Future.wait([saturday, sunday]);

    expect(provider.selectedDayType, DayType.niedziela);
    expect(provider.obiegNumbers.map((o) => o.obiegNumber), ['S1']);
  });
}
