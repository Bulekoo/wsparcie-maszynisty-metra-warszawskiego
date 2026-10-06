import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/break_option.dart';
import 'package:maszynista_metra/models/stop_time.dart';
import 'package:maszynista_metra/models/train_run.dart';
import 'package:maszynista_metra/utils/break_resume_calculator.dart';

StopTime _s(int seq, String code, int seconds, {String? note}) => StopTime(
      runId: 1,
      sequence: seq,
      stationCode: code,
      scheduledSeconds: seconds,
      note: note,
    );

TrainRun _run(String obieg, List<StopTime> stops, {int id = 1}) => TrainRun(
      id: id,
      lineId: 1,
      dayType: 'powszedni',
      obiegNumber: obieg,
      stopTimes: stops,
    );

/// Mini-linia syntetyczna S1..S5 (jak M1's A1..A23, tylko krótsza), każdy
/// kurs to pełne okrążenie tam i z powrotem — dokładnie jak prawdziwe dane
/// (patrz plan): S1,S2,S3,S4,S5,S4,S3,S2,S1.
List<StopTime> _fullLoop(int startSeconds, {int stepSeconds = 60}) {
  const codes = ['S1', 'S2', 'S3', 'S4', 'S5', 'S4', 'S3', 'S2', 'S1'];
  return [
    for (var i = 0; i < codes.length; i++)
      _s(i + 1, codes[i], startSeconds + i * stepSeconds),
  ];
}

void main() {
  group('walkForTargetSequence — stacja środkowa (S3)', () {
    // 3 pełne okrążenia tego samego obiegu, po 600s przerwy na zawrócenie.
    final chain = [
      _run('5', _fullLoop(0), id: 1),
      _run('5', _fullLoop(1080), id: 2),
      _run('5', _fullLoop(2160), id: 3),
    ];

    test('połówka (0.5 koła): sąsiednie wystąpienie w tym samym kursie, przeciwny kierunek', () {
      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 2, // S3, seq3, t=120 (noga w tę stronę)
        remainingTargets: targetSequenceForOption(KoloBreakOption(1), 'S3'),
      );
      final found = step as BreakWalkFound;
      expect(found.run.id, 1);
      expect(found.stop.stationCode, 'S3');
      expect(found.stop.sequence, 7); // powrotna noga, ten sam kurs
      expect(found.elapsedScheduledSeconds, 240);
      expect(
        isDirectionConsistent(
          startRun: chain[0],
          startStop: chain[0].stopTimes[2],
          targetRun: found.run,
          targetStop: found.stop,
          requiredDirectionParity: requiredDirectionParityForOption(KoloBreakOption(1)),
        ),
        isTrue,
      );
    });

    test('całe koło (1.0): ta sama pozycja w NASTĘPNYM kursie, ten sam kierunek', () {
      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 2,
        remainingTargets: targetSequenceForOption(KoloBreakOption(2), 'S3'),
      );
      final found = step as BreakWalkFound;
      expect(found.run.id, 2);
      expect(found.stop.sequence, 3);
      expect(
        isDirectionConsistent(
          startRun: chain[0],
          startStop: chain[0].stopTimes[2],
          targetRun: found.run,
          targetStop: found.stop,
          requiredDirectionParity: requiredDirectionParityForOption(KoloBreakOption(2)),
        ),
        isTrue,
      );
    });

    test('półtora koła (1.5): przeciwny kierunek', () {
      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 2,
        remainingTargets: targetSequenceForOption(KoloBreakOption(3), 'S3'),
      );
      final found = step as BreakWalkFound;
      expect(found.run.id, 2);
      expect(found.stop.sequence, 7);
      expect(
        isDirectionConsistent(
          startRun: chain[0],
          startStop: chain[0].stopTimes[2],
          targetRun: found.run,
          targetStop: found.stop,
          requiredDirectionParity: requiredDirectionParityForOption(KoloBreakOption(3)),
        ),
        isTrue,
      );
    });

    test('dwa koła (2.0): ten sam kierunek, w kursie o 2 dalej', () {
      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 2,
        remainingTargets: targetSequenceForOption(KoloBreakOption(4), 'S3'),
      );
      final found = step as BreakWalkFound;
      expect(found.run.id, 3);
      expect(found.stop.sequence, 3);
      expect(
        isDirectionConsistent(
          startRun: chain[0],
          startStop: chain[0].stopTimes[2],
          targetRun: found.run,
          targetStop: found.stop,
          requiredDirectionParity: requiredDirectionParityForOption(KoloBreakOption(4)),
        ),
        isTrue,
      );
    });
  });

  group('walkForTargetSequence — kraniec (S1), tylko warianty całokołowe', () {
    final chain = [
      _run('5', _fullLoop(0), id: 1),
      _run('5', _fullLoop(1080), id: 2),
      _run('5', _fullLoop(2160), id: 3),
    ];

    test('koło (1.0 z krańca): początek NASTĘPNEGO kursu, ten sam kierunek', () {
      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 0, // S1, seq1, t=0
        remainingTargets: targetSequenceForOption(KoloBreakOption(2), 'S1'),
      );
      final found = step as BreakWalkFound;
      expect(found.run.id, 2);
      expect(found.stop.sequence, 1);
      expect(
        isDirectionConsistent(
          startRun: chain[0],
          startStop: chain[0].stopTimes[0],
          targetRun: found.run,
          targetStop: found.stop,
          requiredDirectionParity: requiredDirectionParityForOption(KoloBreakOption(2)),
        ),
        isTrue,
      );
    });

    test('dwa koła z krańca: początek kursu o 2 dalej', () {
      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 0,
        remainingTargets: targetSequenceForOption(KoloBreakOption(4), 'S1'),
      );
      final found = step as BreakWalkFound;
      expect(found.run.id, 3);
      expect(found.stop.sequence, 1);
    });
  });

  group('walkForTargetSequence — szczeniak/godzina, oba kierunki startowe', () {
    // Dom = S2, bliski kraniec = S1, daleki kraniec = S5.
    final chain = [
      _run('5', _fullLoop(0), id: 1),
      _run('5', _fullLoop(1080), id: 2),
    ];
    final option = TerminusRoundTripBreakOption(terminusStationCode: 'S1', label: 'Szczeniak');

    test('krótki wariant: start już w stronę bliskiego krańca — mały elapsed', () {
      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 6, // S2, seq7, t=360, noga powrotna (w stronę S1)
        remainingTargets: targetSequenceForOption(option, 'S2'),
      );
      final found = step as BreakWalkFound;
      expect(found.run.id, 2);
      expect(found.stop.stationCode, 'S2');
      expect(found.stop.sequence, 2);
      // Bez sprawdzenia kierunku dla tego typu opcji — patrz doc-comment
      // requiredDirectionParityForOption.
      expect(requiredDirectionParityForOption(option), isNull);
    });

    test('długi wariant: start w PRZECIWNĄ stronę — musi dokończyć swoją nogę, duży elapsed', () {
      final short = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 6,
        remainingTargets: targetSequenceForOption(option, 'S2'),
      ) as BreakWalkFound;

      final long = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 1, // S2, seq2, t=60, noga w tę stronę (w stronę S5)
        remainingTargets: targetSequenceForOption(option, 'S2'),
      ) as BreakWalkFound;

      expect(
        long.elapsedScheduledSeconds,
        greaterThan(short.elapsedScheduledSeconds),
        reason: 'jadąc w złą stronę pociąg musi najpierw dokończyć bieżącą nogę do drugiego krańca',
      );
      // Oba warianty muszą trafić na tę samą fizyczną parę (kraniec, potem
      // dom) — inaczej różnią się tylko czasem dojazdu, nie trasą docelową.
      expect(long.stop.stationCode, 'S2');
    });
  });

  group('walkForTargetSequence — zmiana obiegu (handoff)', () {
    test('notatka z realnym numerem obiegu zwraca BreakWalkNeedsObieg z poprawnym numerem i celami', () {
      final stops = _fullLoop(0);
      // Nadpisz notatkę na ostatnim przystanku kursu.
      final withNote = [
        ...stops.sublist(0, stops.length - 1),
        _s(stops.length, stops.last.stationCode, stops.last.scheduledSeconds!, note: 'przechodzi na obieg 7'),
      ];
      final chain = [_run('5', withNote, id: 1)];

      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 0,
        remainingTargets: targetSequenceForOption(KoloBreakOption(2), 'S1'),
      );
      final needsObieg = step as BreakWalkNeedsObieg;
      expect(needsObieg.obiegNumber, '7');
      expect(needsObieg.remainingTargets, ['S1']); // pierwsze S1 (seq9) już skonsumowane
      // Godzina przejęcia = ostatni realny przystanek łańcucha (S1, t=480).
      expect(needsObieg.handoffAtSeconds, 480);
    });

    test('handoffAtSeconds niesie oś znormalizowaną — po przejściu przez północ jest doliczone +24h', () {
      // Kurs 23:55 → po północy; notatka o handoffie na końcu.
      final stops = _fullLoop(23 * 3600 + 55 * 60);
      final wrapped = [
        for (final s in stops)
          _s(s.sequence, s.stationCode, s.scheduledSeconds! % 86400,
              note: s.sequence == stops.length ? 'dalej ob. 12' : null),
      ];
      final chain = [_run('5', wrapped, id: 1)];
      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 0,
        remainingTargets: targetSequenceForOption(KoloBreakOption(4), 'S1'),
      ) as BreakWalkNeedsObieg;
      expect(step.handoffAtSeconds, 23 * 3600 + 55 * 60 + 480);
    });

    test('firstRunIndexAtOrAfter: po handoffie o 15:20 wędrówka rusza od kursu 15:28, nie od porannego', () {
      // Obieg 12 jeździ od rana — jego poranne kursy odjechały, zanim ten
      // skład go przejął (dokładnie ten scenariusz zwracał kurs 05:20 jako
      // miejsce powrotu z przerwy zgłoszonej o 15:00).
      final chain = [
        _run('12', _fullLoop(5 * 3600 + 20 * 60), id: 1),
        _run('12', _fullLoop(9 * 3600), id: 2),
        _run('12', _fullLoop(15 * 3600 + 28 * 60), id: 3),
        _run('12', _fullLoop(17 * 3600), id: 4),
      ];
      expect(firstRunIndexAtOrAfter(chain: chain, handoffAtSeconds: 15 * 3600 + 20 * 60), 2);
      // Dokładnie równa godzina startu też liczy się jako "po przejęciu".
      expect(firstRunIndexAtOrAfter(chain: chain, handoffAtSeconds: 15 * 3600 + 28 * 60), 2);
      expect(firstRunIndexAtOrAfter(chain: chain, handoffAtSeconds: 4 * 3600), 0);
    });

    test('firstRunIndexAtOrAfter: nowy obieg bez kursów po przejęciu => -1 (nie poranny kurs)', () {
      final chain = [
        _run('12', _fullLoop(5 * 3600 + 20 * 60), id: 1),
        _run('12', _fullLoop(9 * 3600), id: 2),
      ];
      expect(firstRunIndexAtOrAfter(chain: chain, handoffAtSeconds: 15 * 3600 + 20 * 60), -1);
    });

    test('firstRunIndexAtOrAfter: handoff po północy trafia na kurs nocny z gołą godziną, nie na poranny', () {
      // Oś poprzedniego łańcucha ma już +24h (0:30 = 88200), a kurs nocny
      // nowego obiegu ma w danych gołe 0:45 (2700) i isNight bez znaczenia.
      final chain = [
        _run('S23', _fullLoop(5 * 3600 + 20 * 60), id: 1),
        _run('S23', _fullLoop(45 * 60), id: 2),
      ];
      expect(firstRunIndexAtOrAfter(chain: chain, handoffAtSeconds: 86400 + 30 * 60), 1);
      // To samo bez doliczonej doby (łańcuch zaczął się już po północy).
      expect(firstRunIndexAtOrAfter(chain: chain, handoffAtSeconds: 30 * 60), 1);
    });

    test('brak dalszych kursów i brak notatki => koniec obsługi', () {
      final chain = [_run('5', _fullLoop(0), id: 1)];
      final step = walkForTargetSequence(
        chain: chain,
        startRunIndex: 0,
        startStopIndex: 0,
        remainingTargets: targetSequenceForOption(KoloBreakOption(4), 'S1'), // wymaga kolejnych kursów, których nie ma
      );
      expect(step, isA<BreakWalkEndOfService>());
    });
  });

  group('classifyHandoffNote — pełna klasyfikacja wg znalezionego korpusu', () {
    test('rozpoznaje różne zapisy realnego handoffu, zachowując prefiks literowy', () {
      final cases = {
        'przechodzi na obieg 7': '7',
        'przechodzi na obieg nr 9': '9',
        'ob..5': '5',
        'ob.. 11': '11',
        'ob.1': '1',
        'ob.2': '2',
        'P2 ob..2': '2',
        'P1 ob..8': '8',
        'rano próba A23-A1 t.2 i przejście na ob.. 4': '4',
        'skład jedzie na A23 i z pasażerami, przechodzi na obieg 11': '11',
      };
      for (final entry in cases.entries) {
        final result = classifyHandoffNote(entry.key);
        expect(result.obiegNumber, entry.value, reason: 'notatka: "${entry.key}"');
        expect(result.issue, isNull, reason: 'notatka: "${entry.key}"');
      }
    });

    test('rozpoznaje notatki wymagające ręcznej decyzji, PRZED ogólnym wzorcem handoffu', () {
      expect(
        classifyHandoffNote('podmienia pociągi na sprzątanie, przechodzi na S24 dnia kolejnego').issue,
        HandoffIssue.nextDay,
      );
      expect(
        classifyHandoffNote('docelowo na nocleg A23 tor 4. ob.S23').issue,
        HandoffIssue.endOfService,
      );
      expect(
        classifyHandoffNote(
          'W uzgodnieniu z Dysp.Elektr. przejście na inny obieg lub odstawienie w tunelu albo dodatkowy przejazd A23-A1',
        ).issue,
        HandoffIssue.ambiguousOperatorDiscretion,
      );
    });

    test('gołe oznaczenia stacji/liter i puste notatki to NIE handoff', () {
      for (final note in ['A18', 'A23', 'N', 'E', null, '']) {
        final result = classifyHandoffNote(note);
        expect(result.obiegNumber, isNull, reason: 'notatka: "$note"');
        expect(result.issue, isNull, reason: 'notatka: "$note"');
      }
    });

    test('wzmianka o "ob"/"obieg" bez wyciągalnego numeru => unrecognizedFormat', () {
      expect(
        classifyHandoffNote('coś tam ob coś dziwnego bez liczby').issue,
        HandoffIssue.unrecognizedFormat,
      );
    });
  });

  group('korpus notatek — tripwire przeciwko realnym danym', () {
    test('każda notatka na ostatnim stop_time każdego kursu w schedules.json klasyfikuje się bez wyjątku', () {
      final raw = File('assets/schedules.json').readAsStringSync();
      final data = json.decode(raw) as Map<String, dynamic>;
      final runs = data['runs'] as Map<String, dynamic>;

      var checked = 0;
      for (final lineRuns in runs.values) {
        for (final dayRuns in (lineRuns as Map<String, dynamic>).values) {
          for (final run in dayRuns as List) {
            final stops = (run as Map<String, dynamic>)['stops'] as List;
            if (stops.isEmpty) continue;
            final lastNote = (stops.last as Map<String, dynamic>)['note'] as String?;
            // Samo wywołanie nie powinno nigdy rzucić wyjątku — to jest
            // najważniejsza własność tego testu (przyszła notatka o nowym
            // kształcie ma dać jawny, przewidywalny wynik, nie crash).
            final result = classifyHandoffNote(lastNote);
            // Realny handoff zawsze niesie numer obiegu w rozpoznawalnym
            // formacie (litery+cyfry), nigdy pusty string.
            if (result.obiegNumber != null) {
              expect(result.obiegNumber, isNotEmpty, reason: 'notatka: "$lastNote"');
              expect(RegExp(r'^[A-Z]{0,2}\d+$').hasMatch(result.obiegNumber!), isTrue,
                  reason: 'notatka: "$lastNote" -> "${result.obiegNumber}"');
            }
            checked++;
          }
        }
      }
      expect(checked, greaterThan(1000), reason: 'sanity check że w ogóle coś sprawdziliśmy');
    });
  });
}
