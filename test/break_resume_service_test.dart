import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/data/repositories/schedule_repository.dart';
import 'package:maszynista_metra/models/break_option.dart';
import 'package:maszynista_metra/models/stop_time.dart';
import 'package:maszynista_metra/models/train_run.dart';
import 'package:maszynista_metra/services/break_resume_service.dart';

StopTime _s(int seq, String code, int seconds, {String? note}) => StopTime(
      runId: 1,
      sequence: seq,
      stationCode: code,
      scheduledSeconds: seconds,
      note: note,
    );

TrainRun _run(String obieg, List<StopTime> stops, {required int id}) => TrainRun(
      id: id,
      lineId: 1,
      dayType: 'powszedni',
      obiegNumber: obieg,
      startSeconds: stops.first.scheduledSeconds,
      stopTimes: stops,
    );

/// Pełne okrążenie S1..S5..S1 (jak w break_resume_calculator_test.dart),
/// z opcjonalną notatką na ostatnim przystanku.
List<StopTime> _fullLoop(int startSeconds, {String? lastNote}) {
  const codes = ['S1', 'S2', 'S3', 'S4', 'S5', 'S4', 'S3', 'S2', 'S1'];
  return [
    for (var i = 0; i < codes.length; i++)
      _s(i + 1, codes[i], startSeconds + i * 60, note: i == codes.length - 1 ? lastNote : null),
  ];
}

/// Repozytorium w pamięci — jedyna metoda, której BreakResumeService używa.
class _FakeScheduleRepository extends ScheduleRepository {
  final Map<String, List<TrainRun>> byObieg;
  _FakeScheduleRepository(this.byObieg);

  @override
  Future<List<TrainRun>> getRunsForObieg(int lineId, String dayType, String obiegNumber) async =>
      byObieg[obiegNumber] ?? const [];
}

void main() {
  group('BreakResumeService — handoff na inny obieg', () {
    // Obieg 5: jeden kurs 15:00 → ~15:08 na S1 z notatką "dalej ob. 12".
    // Obieg 12 jeździ od rana (05:20, 09:00) i po handoffie (15:28, 17:00).
    final obieg5 = [_run('5', _fullLoop(15 * 3600, lastNote: 'dalej ob. 12'), id: 1)];
    final obieg12 = [
      _run('12', _fullLoop(5 * 3600 + 20 * 60), id: 10),
      _run('12', _fullLoop(9 * 3600), id: 11),
      _run('12', _fullLoop(15 * 3600 + 28 * 60), id: 12),
      _run('12', _fullLoop(17 * 3600), id: 13),
    ];

    test('po handoffie wraca kurs obiegu 12 PO godzinie przejęcia, nie poranny', () async {
      final service = BreakResumeService(
        repository: _FakeScheduleRepository({'5': obieg5, '12': obieg12}),
      );
      final outcome = await service.resolve(
        lineId: 1,
        dayType: 'powszedni',
        startRun: obieg5.first,
        startStop: obieg5.first.stopTimes[2], // S3 o 15:02, w stronę S5
        option: KoloBreakOption(2), // całe koło: ta sama pozycja w następnym kursie
        startedAt: DateTime(2026, 9, 29, 15, 2),
      );
      final found = outcome as BreakResumeFound;
      expect(found.result.run.obiegNumber, '12');
      // Przed poprawką: pierwszy kurs z S3 w obiegu 12, czyli poranny 05:20 (id 10).
      expect(found.result.run.id, 12);
      expect(found.result.stop.stationCode, 'S3');
      expect(found.result.involvedObiegHandoff, isTrue);
      expect(found.result.eta, isNull);
    });

    test('nowy obieg nie ma już kursów po przejęciu => odmowa, nie poranny kurs', () async {
      final service = BreakResumeService(
        repository: _FakeScheduleRepository({
          '5': obieg5,
          '12': obieg12.sublist(0, 2),
        }),
      );
      final outcome = await service.resolve(
        lineId: 1,
        dayType: 'powszedni',
        startRun: obieg5.first,
        startStop: obieg5.first.stopTimes[2],
        option: KoloBreakOption(2),
        startedAt: DateTime(2026, 9, 29, 15, 2),
      );
      expect(outcome, isA<BreakResumeFailed>());
      expect((outcome as BreakResumeFailed).reasonLabel, contains('12'));
    });
  });
}
