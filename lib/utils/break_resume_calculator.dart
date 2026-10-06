import '../models/break_option.dart';
import '../models/stop_time.dart';
import '../models/train_run.dart';
import 'service_day_seconds.dart';
import 'station_direction.dart';

/// Wynik wędrówki po jednym już wczytanym łańcuchu kursów (jedno wywołanie
/// [walkForTargetSequence]) — patrz tam.
sealed class BreakWalkStep {
  const BreakWalkStep();
}

class BreakWalkFound extends BreakWalkStep {
  final TrainRun run;
  final StopTime stop;

  /// Sekundy rozkładowe (znormalizowane, bez zawijania o północy) między
  /// pozycją startową a [stop] — TYLKO w ramach tego jednego łańcucha. Gdy
  /// wędrówka przeszła przez zmianę obiegu (patrz [BreakWalkNeedsObieg]),
  /// czas nie jest sumowany między łańcuchami (patrz komentarz w
  /// BreakResumeService) — ETA jest wtedy pokazywane jako niedostępne, żeby
  /// nie prezentować pewnie wyglądającej, ale niepewnej liczby.
  final int elapsedScheduledSeconds;

  const BreakWalkFound({
    required this.run,
    required this.stop,
    required this.elapsedScheduledSeconds,
  });
}

/// Łańcuch się skończył, a notatka na ostatnim stop_time jednoznacznie
/// wskazuje inny obieg — trzeba doczytać jego kursy (ScheduleRepository) i
/// wznowić wędrówkę tą samą listą [remainingTargets].
class BreakWalkNeedsObieg extends BreakWalkStep {
  final String obiegNumber;
  final List<String> remainingTargets;

  /// Rozkładowy czas ostatniego realnego przystanku tego łańcucha (w jego
  /// znormalizowanej osi, patrz [walkForTargetSequence]) — czyli godzina, o
  /// której skład faktycznie przechodzi na [obiegNumber]. Bez niej wędrówka
  /// po nowym łańcuchu zaczynała się od jego PIERWSZEGO kursu (od rana) i
  /// pierwsze napotkanie stacji docelowej w porannym kursie wracało jako
  /// miejsce powrotu z przerwy zgłoszonej o 15:00 — patrz
  /// [firstRunIndexAtOrAfter]. Null tylko, gdy łańcuch nie miał żadnego
  /// przystanku z godziną (dane uszkodzone).
  final int? handoffAtSeconds;

  const BreakWalkNeedsObieg({
    required this.obiegNumber,
    required this.remainingTargets,
    required this.handoffAtSeconds,
  });
}

class BreakWalkUnresolvable extends BreakWalkStep {
  final String? rawNote;
  final HandoffIssue reason;

  const BreakWalkUnresolvable({required this.rawNote, required this.reason});
}

/// Łańcuch skończył się dziś bez żadnej notatki o kontynuacji (ani realnego
/// handoffu, ani problemu) — np. lista kursów po prostu się wyczerpała.
class BreakWalkEndOfService extends BreakWalkStep {
  const BreakWalkEndOfService();
}

enum HandoffIssue {
  /// Notatka opisuje decyzję do podjęcia przez dyspozytora w danej chwili
  /// (kilka wariantów do wyboru) — nie da się tego rozstrzygnąć automatycznie.
  ambiguousOperatorDiscretion,

  /// Przejście na obieg następnego dnia rozkładowego — poza zasięgiem
  /// jednej przerwy w ramach tej samej służby.
  nextDay,

  /// Skład kończy jazdę (nocleg / odstawienie), nie przechodzi na żaden
  /// realny, dalej jeżdżący obieg.
  endOfService,

  /// Notatka zawiera fragment sugerujący handoff ("ob"/"obieg"), ale numeru
  /// obiegu nie dało się jednoznacznie wyciągnąć — bezpieczniej zgłosić "nie
  /// da się ustalić" niż zgadywać.
  unrecognizedFormat,

  /// Kierunek jazdy na znalezionym przystanku nie zgadza się z tym, jakiego
  /// wymaga wybrana opcja przerwy (patrz [requiredDirectionParityForOption])
  /// — zabezpieczenie na wypadek złamania symetrii lustrzanej kursu (np.
  /// pierwszy, częściowy kurs obiegu w danym dniu).
  directionMismatch,

  /// Wędrówka przekroczyła rozsądny limit zmian obiegu — zabezpieczenie
  /// przed nieskończoną/bardzo długą pętlą przy nietypowych danych.
  tooManyHops,
}

/// Klasyfikuje notatkę na (potencjalnie) ostatnim stop_time kursu.
/// Kolejność sprawdzeń ma znaczenie: słowa kluczowe end-of-service/ambiguous
/// muszą być sprawdzone PRZED ogólnym wzorcem "ob"/"obieg", inaczej np.
/// "docelowo na nocleg A23 tor 4. ob.S23" zostałby błędnie rozwiązany jako
/// zwykły handoff do obiegu S23, zamiast poprawnie jako odstawienie.
///
/// Zwraca (numer obiegu, null) dla realnego handoffu, (null, powód) dla
/// notatki wymagającej ręcznej decyzji, albo (null, null) gdy notatka w
/// ogóle nie dotyczy zmiany obiegu (np. gołe oznaczenie stacji) — w tym
/// ostatnim przypadku wędrówka po prostu kontynuuje na kolejnym kursie tego
/// samego obiegu, tak jakby notatki nie było.
({String? obiegNumber, HandoffIssue? issue}) classifyHandoffNote(String? note) {
  if (note == null || note.trim().isEmpty) return (obiegNumber: null, issue: null);
  final lower = note.toLowerCase();

  if (lower.contains('w uzgodnieniu') || (lower.contains(' lub ') && lower.contains(' albo '))) {
    return (obiegNumber: null, issue: HandoffIssue.ambiguousOperatorDiscretion);
  }
  if (lower.contains('dnia kolejnego') || lower.contains('dnia następnego')) {
    return (obiegNumber: null, issue: HandoffIssue.nextDay);
  }
  if (lower.contains('nocleg') || lower.contains('odstawien')) {
    return (obiegNumber: null, issue: HandoffIssue.endOfService);
  }

  // "ob"/"obieg" + opcjonalne kropki/"nr" + numer, opcjonalnie z prefiksem
  // literowym (S23, D12..D22, RR01) — prefiks wyciągamy W CAŁOŚCI, bez
  // obcinania (sama liczba mogłaby wskazywać zupełnie inny, ale też realny,
  // obieg).
  final handoffMatch = RegExp(
    r'ob(?:ieg)?\.{0,2}\s*(?:nr\.?\s*)?([a-ząćęłńóśźż]{0,2}\d+)',
  ).firstMatch(lower);
  if (handoffMatch != null) {
    return (obiegNumber: handoffMatch.group(1)!.toUpperCase(), issue: null);
  }

  // Zawiera "ob" jako fragment sugerujący handoff, ale nie udało się
  // wyciągnąć numeru — potencjalny near-miss, bezpieczniej zgłosić problem
  // niż zignorować.
  if (RegExp(r'\bob(ieg)?\b').hasMatch(lower)) {
    return (obiegNumber: null, issue: HandoffIssue.unrecognizedFormat);
  }

  // Brak jakiegokolwiek śladu "ob"/"obieg" — to nie jest notatka o zmianie
  // obiegu (gołe oznaczenie stacji, komentarz opisowy itp.), kontynuujemy
  // normalnie.
  return (obiegNumber: null, issue: null);
}

/// Sekwencja kodów stacji, które trzeba po kolei napotkać (wśród realnych
/// przystanków), żeby uznać opcję przerwy za rozwiązaną. Dla opcji kołowych
/// to N kopii stacji domowej (N-te napotkanie = szukany przystanek); dla
/// szczeniaka/godziny to [kraniec, dom] — najpierw dojazd do wskazanego
/// krańca, potem powrót do domu.
List<String> targetSequenceForOption(BreakOption option, String homeStationCode) =>
    switch (option) {
      KoloBreakOption(halfKoloUnits: final n) => List.filled(n, homeStationCode),
      TerminusRoundTripBreakOption(terminusStationCode: final terminus) => [
          terminus,
          homeStationCode,
        ],
    };

/// 0 = wracasz w tym samym kierunku co przed przerwą, 1 = w przeciwnym,
/// null = sprawdzenie kierunku nie ma tu zastosowania.
///
/// Dla opcji kołowych wynika wprost z parzystości: każdy krok "do
/// następnego wystąpienia stacji domowej" mija dokładnie jeden kraniec, więc
/// N jednostek pół koła = N minięć krańca = kierunek zależny od parzystości
/// N. Dla szczeniaka/godziny NIE MA jednej stałej odpowiedzi — to, czy
/// powrót wypadnie w tym samym czy przeciwnym kierunku, zależy od tego, w
/// którą stronę maszynista akurat jechał w chwili zgłoszenia (stąd zresztą
/// bierze się różnica między "krótkim" a "długim" wariantem, patrz plan) —
/// próba sprawdzenia stałej parzystości dawałaby fałszywe alarmy na
/// poprawnie wyliczonych wynikach, więc świadomie nie sprawdzamy kierunku
/// dla tego typu opcji w ogóle (sama sekwencja celów — kraniec, potem dom —
/// jest już z konstrukcji fizycznie poprawna, niezależnie od symetrii kursu).
int? requiredDirectionParityForOption(BreakOption option) => switch (option) {
      KoloBreakOption(halfKoloUnits: final n) => n % 2,
      TerminusRoundTripBreakOption() => null,
    };

/// Wędrówka po JEDNYM już wczytanym łańcuchu kursów (getRunsForObieg) —
/// zdejmuje po kolei stacje z [remainingTargets] napotykane wśród realnych
/// przystanków (scheduledSeconds != null), zaczynając ŚCIŚLE PO
/// (startRunIndex, startStopIndex). Notatkę sprawdza WYŁĄCZNIE na
/// stopTimes.last każdego kursu, gdy trzeba przejść do następnego —
/// potwierdzone korpusowo (patrz plan), że handoff nigdy nie występuje w
/// środku kursu.
///
/// [startStopIndex] = -1 oznacza "zacznij od samego początku kursu o
/// indeksie [startRunIndex]" — używane przy wznowieniu po zmianie obiegu.
BreakWalkStep walkForTargetSequence({
  required List<TrainRun> chain,
  required int startRunIndex,
  required int startStopIndex,
  required List<String> remainingTargets,
}) {
  final targets = List<String>.from(remainingTargets);
  if (targets.isEmpty) {
    return const BreakWalkUnresolvable(rawNote: null, reason: HandoffIssue.tooManyHops);
  }

  int? prevNormalized;
  if (startRunIndex >= 0 &&
      startRunIndex < chain.length &&
      startStopIndex >= 0 &&
      startStopIndex < chain[startRunIndex].stopTimes.length) {
    prevNormalized = chain[startRunIndex].stopTimes[startStopIndex].scheduledSeconds;
  }
  var offset = 0;
  var elapsed = 0;

  for (var runIndex = startRunIndex; runIndex < chain.length; runIndex++) {
    final run = chain[runIndex];
    final stops = run.stopTimes;
    final firstStopIndex = runIndex == startRunIndex ? startStopIndex + 1 : 0;

    for (var i = firstStopIndex; i < stops.length; i++) {
      final stop = stops[i];
      final raw = stop.scheduledSeconds;
      if (raw == null) continue;

      var v = raw;
      if (prevNormalized != null && v + offset < prevNormalized - 60) offset += 86400;
      v += offset;
      if (prevNormalized != null) elapsed += v - prevNormalized;
      prevNormalized = v;

      if (stop.stationCode == targets.first) {
        targets.removeAt(0);
        if (targets.isEmpty) {
          return BreakWalkFound(run: run, stop: stop, elapsedScheduledSeconds: elapsed);
        }
      }
    }

    if (stops.isEmpty) return const BreakWalkEndOfService();
    final classified = classifyHandoffNote(stops.last.note);
    if (classified.issue != null) {
      return BreakWalkUnresolvable(rawNote: stops.last.note, reason: classified.issue!);
    }
    if (classified.obiegNumber != null) {
      return BreakWalkNeedsObieg(
        obiegNumber: classified.obiegNumber!,
        remainingTargets: targets,
        handoffAtSeconds: prevNormalized,
      );
    }
    // Brak handoffu na tym kursie — kontynuuj na kolejnym w TYM SAMYM
    // łańcuchu (pętla for idzie dalej).
  }

  return const BreakWalkEndOfService();
}

/// Indeks pierwszego kursu w [chain] (łańcuch obiegu, na który skład
/// przechodzi), który zaczyna się nie wcześniej niż [handoffAtSeconds]
/// (patrz [BreakWalkNeedsObieg.handoffAtSeconds]) — od niego trzeba wznowić
/// wędrówkę, bo wcześniejsze kursy nowego obiegu już odjechały, zanim ten
/// skład go przejął. -1, gdy nowy obieg nie ma już dziś żadnego kursu po
/// przejęciu (lepiej odmówić niż wskazać poranny kurs sprzed kilku godzin).
///
/// Oba czasy porównywane w sekundach DOBY ROZKŁADOWEJ (patrz
/// [serviceDaySeconds]): oś wędrówki po poprzednim łańcuchu może już mieć
/// doliczone +24h za przejście przez północ, a kursy nowego obiegu mają gołe
/// godziny — po zrzutowaniu obu na jedną dobę rozkładową handoff o 0:30
/// (po północy) poprawnie trafia na kurs 0:45, a nie na poranny 5:20.
int firstRunIndexAtOrAfter({
  required List<TrainRun> chain,
  required int handoffAtSeconds,
}) {
  final handoff = serviceDaySeconds(handoffAtSeconds % 86400);
  for (var i = 0; i < chain.length; i++) {
    int? start;
    for (final stop in chain[i].stopTimes) {
      if (stop.scheduledSeconds != null) {
        start = stop.scheduledSeconds;
        break;
      }
    }
    start ??= chain[i].startSeconds;
    if (start == null) continue;
    if (serviceDaySeconds(start) >= handoff) return i;
  }
  return -1;
}

/// Sprawdza, czy kierunek jazdy na znalezionym przystanku zgadza się z tym,
/// jakiego wymaga wybrana opcja przerwy — zabezpieczenie przed cichym
/// zwróceniem złego przystanku, gdy symetria lustrzana kursu jest złamana
/// (patrz doc-comment [BreakWalkFound]). Zwraca false też, gdy kierunku nie
/// da się ustalić w ogóle (traktujemy to jako "nie da się potwierdzić", nie
/// jako "zgadza się").
bool isDirectionConsistent({
  required TrainRun startRun,
  required StopTime startStop,
  required TrainRun targetRun,
  required StopTime targetStop,
  required int? requiredDirectionParity,
}) {
  if (requiredDirectionParity == null) return true;
  final startDirection = runDirectionAtStop(startRun, startStop.sequence);
  final targetDirection = runDirectionAtStop(targetRun, targetStop.sequence);
  if (startDirection == null || targetDirection == null) return false;
  final sameDirection = startDirection == targetDirection;
  return requiredDirectionParity == 0 ? sameDirection : !sameDirection;
}
