import '../data/repositories/schedule_repository.dart';
import '../models/break_option.dart';
import '../models/stop_time.dart';
import '../models/train_run.dart';
import '../utils/break_resume_calculator.dart';

class BreakResumeResult {
  final TrainRun run;
  final StopTime stop;

  /// Szacowany rzeczywisty czas powrotu — null, gdy wędrówka przeszła przez
  /// zmianę obiegu (patrz [involvedObiegHandoff]): czas rozkładowy nie da
  /// się wtedy wiarygodnie zsumować między dwoma niezależnymi łańcuchami
  /// kursów, więc lepiej pokazać "czas nieznany" niż pewnie wyglądającą,
  /// ale niepewną liczbę.
  final DateTime? eta;
  final bool involvedObiegHandoff;

  const BreakResumeResult({
    required this.run,
    required this.stop,
    required this.eta,
    required this.involvedObiegHandoff,
  });
}

sealed class BreakResumeOutcome {
  const BreakResumeOutcome();
}

class BreakResumeFound extends BreakResumeOutcome {
  final BreakResumeResult result;
  const BreakResumeFound(this.result);
}

class BreakResumeFailed extends BreakResumeOutcome {
  final String reasonLabel;
  const BreakResumeFailed(this.reasonLabel);
}

/// Cienki wrapper I/O wokół walkForTargetSequence — jedyne miejsce
/// dotykające ScheduleRepository w tej funkcji. Dogrywa kolejne łańcuchy
/// obiegów przy handoffie (patrz BreakWalkNeedsObieg), z limitem skoków na
/// wypadek nietypowych/zapętlonych danych.
class BreakResumeService {
  final ScheduleRepository _repository;

  BreakResumeService({ScheduleRepository? repository})
      : _repository = repository ?? ScheduleRepository();

  static const _maxHops = 5;

  Future<BreakResumeOutcome> resolve({
    required int lineId,
    required String dayType,
    required TrainRun startRun,
    required StopTime startStop,
    required BreakOption option,
    required DateTime startedAt,
  }) async {
    var targets = targetSequenceForOption(option, startStop.stationCode);
    final requiredParity = requiredDirectionParityForOption(option);

    var chain = await _repository.getRunsForObieg(lineId, dayType, startRun.obiegNumber);
    var runIndex = chain.indexWhere((r) => r.id == startRun.id);
    if (runIndex == -1) {
      // Świeżo wczytany łańcuch nie zawiera startRun z jakiegoś powodu
      // (np. rozjazd stanu po odświeżeniu) — użyj go bezpośrednio jako
      // punktu startowego zamiast zawodzić na starcie.
      chain = [startRun, ...chain];
      runIndex = 0;
    }
    var stopIndex = chain[runIndex].stopTimes.indexWhere((s) => s.sequence == startStop.sequence);

    var hopCount = 0;
    var involvedHandoff = false;

    while (true) {
      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: runIndex,
        startStopIndex: stopIndex,
        remainingTargets: targets,
      );

      switch (step) {
        case BreakWalkFound(:final run, :final stop, :final elapsedScheduledSeconds):
          if (!isDirectionConsistent(
            startRun: startRun,
            startStop: startStop,
            targetRun: run,
            targetStop: stop,
            requiredDirectionParity: requiredParity,
          )) {
            return const BreakResumeFailed(
              'Nie udało się jednoznacznie ustalić kierunku powrotu — sprawdź ręcznie.',
            );
          }
          return BreakResumeFound(
            BreakResumeResult(
              run: run,
              stop: stop,
              eta: involvedHandoff ? null : startedAt.add(Duration(seconds: elapsedScheduledSeconds)),
              involvedObiegHandoff: involvedHandoff,
            ),
          );

        case BreakWalkNeedsObieg(:final obiegNumber, :final remainingTargets, :final handoffAtSeconds):
          hopCount++;
          if (hopCount > _maxHops) {
            return const BreakResumeFailed('Zbyt wiele zmian obiegu — sprawdź ręcznie.');
          }
          involvedHandoff = true;
          targets = remainingTargets;
          chain = await _repository.getRunsForObieg(lineId, dayType, obiegNumber);
          if (chain.isEmpty) {
            return BreakResumeFailed('Obieg $obiegNumber nie istnieje w rozkładzie — sprawdź ręcznie.');
          }
          // Nowy obieg jeździ od rana, a skład przejmuje go dopiero o godzinie
          // handoffu — wędrówka musi zacząć od pierwszego kursu PO tej
          // godzinie, inaczej zwracała poranny kurs sprzed wielu godzin jako
          // miejsce powrotu z przerwy (patrz firstRunIndexAtOrAfter).
          if (handoffAtSeconds == null) {
            return BreakResumeFailed(
              'Nie udało się ustalić godziny przejścia na obieg $obiegNumber — sprawdź ręcznie.',
            );
          }
          runIndex = firstRunIndexAtOrAfter(chain: chain, handoffAtSeconds: handoffAtSeconds);
          if (runIndex == -1) {
            return BreakResumeFailed(
              'Obieg $obiegNumber nie ma już dziś kursów po przejęciu — sprawdź ręcznie.',
            );
          }
          stopIndex = -1;

        case BreakWalkUnresolvable(:final reason):
          return BreakResumeFailed(_labelForIssue(reason));

        case BreakWalkEndOfService():
          return const BreakResumeFailed(
            'Obieg kończy się dziś, zanim przerwa dobiegnie końca — sprawdź ręcznie.',
          );
      }
    }
  }

  String _labelForIssue(HandoffIssue reason) => switch (reason) {
        HandoffIssue.ambiguousOperatorDiscretion =>
          'O dalszym obiegu decyduje dyspozytor — sprawdź ręcznie.',
        HandoffIssue.nextDay => 'Obieg przechodzi na kolejny dzień — sprawdź ręcznie.',
        HandoffIssue.endOfService => 'Skład kończy dziś jazdę (nocleg/odstawienie) — sprawdź ręcznie.',
        HandoffIssue.unrecognizedFormat =>
          'Nie rozpoznano notatki o zmianie obiegu — sprawdź ręcznie.',
        HandoffIssue.directionMismatch => 'Nie udało się ustalić kierunku powrotu — sprawdź ręcznie.',
        HandoffIssue.tooManyHops => 'Zbyt wiele zmian obiegu — sprawdź ręcznie.',
      };
}
