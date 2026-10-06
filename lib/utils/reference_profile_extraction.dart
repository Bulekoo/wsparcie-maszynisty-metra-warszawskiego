import 'dart:math';

import '../data/repositories/schedule_repository.dart';
import '../models/departure_confirmation.dart';
import '../models/shift_motion_sample.dart';
import '../models/train_run.dart';
import 'relative_seconds.dart';

/// Jeden "czysty" odcinek (stacja->stacja) wyprowadzony z przejazdu
/// referencyjnego — kandydat do opublikowania jako LineReferenceProfile.
class CandidateLeg {
  final String fromStationCode;
  final String toStationCode;
  final String fromStationName;
  final String toStationName;
  final int legDurationSeconds;
  final int brakingZoneOnsetSeconds;

  CandidateLeg({
    required this.fromStationCode,
    required this.toStationCode,
    required this.fromStationName,
    required this.toStationName,
    required this.legDurationSeconds,
    required this.brakingZoneOnsetSeconds,
  });
}

/// Odcinek liczy się jako "czysty" (nadający się na wzorzec) tylko gdy obie
/// jego strony były w miarę na czas — duże opóźnienie/wyprzedzenie na
/// którymkolwiek końcu zwykle oznacza, że coś nietypowego się działo
/// (nieplanowany postój, ograniczenie prędkości), więc dany przejazd nie
/// jest reprezentatywny dla normalnej jazdy.
const _maxDeltaSecondsForCleanLeg = 120;

/// Górna granica prawdopodobieństwa — dłuższy "odcinek" to najpewniej błędne
/// sparowanie dwóch niesąsiadujących potwierdzeń, nie prawdziwy szlak M1/M2.
const _maxLegDurationSeconds = 1200;

/// Próg "podwyższonej" wartości względem szczytu OKNA PRZESZUKIWANIA (patrz
/// [_searchWindowFraction]), NIE całego odcinka — względny, nie bezwzględny,
/// bo działa niezależnie od tego, jaka oś/czułość była akurat skonfigurowana
/// podczas nagrywania. Celowo NIE liczymy tego od szczytu całego odcinka:
/// ten niemal zawsze wypada na przyspieszeniu zaraz po odjeździe (mocniejsze
/// niż hamowanie na tym torze, zwłaszcza przy hamowaniu odzyskowym), więc
/// próg policzony od niego byłby dla hamowania nieosiągalny — wsteczne
/// skanowanie nigdy nie znalazłoby "podwyższonej" próbki i zawsze spadałoby
/// do awaryjnego [_fallbackBrakingZoneFraction] (potwierdzone w praktyce:
/// strefa hamowania pokazywała się dopiero tuż przed samym przyjazdem).
const _elevatedFraction = 0.4;

/// Wsteczne skanowanie (patrz niżej) nie schodzi głębiej niż do połowy
/// odcinka — chroni przed pomyleniem środkowego wybiegu/jazdy z prawdziwą
/// strefą hamowania.
const _searchWindowFraction = 0.5;

/// Ile kolejnych koszyków PONIŻEJ progu kończy wsteczne śledzenie strefy
/// podwyższonej — 2, nie 1: pojedyncze, chwilowe zejście poniżej progu w
/// trakcie prawdziwego hamowania jest fizycznie normalne (hamowanie nie jest
/// idealnie monotoniczne) i nie powinno przedwcześnie ucinać skanu.
const _belowStreakToStop = 2;

/// Gdy wsteczne skanowanie nie znajdzie wyraźnej granicy w oknie
/// przeszukiwania (np. dane zbyt zaszumione) — bezpieczny domyślny procent:
/// ostatnie 15% odcinka.
const _fallbackBrakingZoneFraction = 0.85;

/// Twardy dolny limit długości strefy hamowania (w sekundach) — niezależnie
/// od tego, co wykryje skan wsteczny ANI fallback powyżej. W praktyce
/// (doświadczenie maszynisty) realne hamowanie do przystanku, od jego
/// początku do faktycznego odjazdu, trwa co najmniej tyle. Chroni przed zbyt
/// późno wyznaczoną strefą — a przez to i za późnym [minArmDelay] w
/// PunctualityClockScreen._resolveCooldown, które w skrajnym przypadku może
/// nawet przyciąć się do 0 i pozbawić metodę "profil wzorcowy" ochrony przed
/// pomyleniem postoju w tunelu z przyjazdem.
const _minBrakingZoneSeconds = 30;

/// Ile sekund przed potwierdzeniem odjazdu z B kończy się okno próbek
/// odcinka A→B. Potwierdzenie (ręczne tapnięcie albo auto po ~400 ms
/// podtrzymanego ruchu) następuje już PO ruszeniu składu, a koszyk próbki
/// trwa 2 s i ma `t` zaokrąglone do startu — koszyk o `t == b.t` sięga więc
/// ~2,5 s za potwierdzenie i zawiera przyspieszenie ODJAZDU z B. W domyślnym
/// trybie magnitude (bez znaku) wyglądał jak "hamowanie" tuż przy b.t: skan
/// wsteczny brał go za początek strefy, dwa koszyki postoju kończyły skan i
/// prawdziwe hamowanie (40–60 s) w ogóle nie było wykrywane — strefa spadała
/// do minimum 30 s, a minArmDelay w PunctualityClockScreen uzbrajał
/// wykrywanie dopiero w chwili przyjazdu. 5 s = koszyk (2 s) + zaokrąglenie
/// (0,5 s) + opóźnienie potwierdzenia do ~2,5 s; postój na B trwa 20–40 s,
/// więc ucięcie tych paru sekund ciszy niczego nie gubi. Nie wolno też
/// "pomijać podwyższonych koszyków na końcu okna" zamiast ich ucinać —
/// zostawałyby w szczycie okna i zawyżały próg [_elevatedFraction] dokładnie
/// tak, jak kiedyś szczyt całego odcinka.
const _postConfirmationGuardSeconds = 5;

/// Fragment odcinka (od odjazdu) użyty do empirycznego ustalenia, który znak
/// odpowiada przyspieszaniu — patrz [_findBrakingOnset]. Pierwsze 30%
/// odcinka z pewnością obejmuje cały wybieg przyspieszenia, nawet na
/// krótszych szlakach.
const _accelDetectionFraction = 0.3;

double _maxAbs(({int t, double avg, double min, double max}) s) => [s.avg.abs(), s.min.abs(), s.max.abs()].reduce(max);

/// Szuka wstecz od końca odcinka momentu, w którym zaczyna się hamowanie —
/// najpierw pomija ciszę postoju na stacji docelowej (dwell), potem śledzi
/// poprzedzającą ją elevated wartość (prawdziwe hamowanie) aż do jej
/// początku. Zwraca null, gdy się nie uda (wtedy wywołujący spada do
/// [_fallbackBrakingZoneFraction]).
///
/// Gdy próbki mają ZNAK (konkretna oś, nie magnitude — sqrt(x²+y²+z²) nigdy
/// nie jest ujemne), hamowanie odróżniamy wprost po kierunku, nie tylko po
/// samej energii — dokładniejsze, bo np. boczne szarpnięcie na łuku ma
/// wysoką magnitude, ale nie ma spójnego znaku hamowania. Kierunku "do
/// przodu" NIE zakładamy z góry jako dodatniego: telefon bywa zamontowany
/// różnie, a nawet po kalibracji axisInverted potrafi się zdarzyć, że
/// przyspieszanie wychodzi na minusie — więc znak przyspieszania ustalamy
/// EMPIRYCZNIE z samego nagrania (szczyt w pierwszej jego części, patrz
/// [_accelDetectionFraction]), a hamowanie to po prostu przeciwny znak.
int? _findBrakingOnset({
  required List<({int t, double avg, double min, double max})> legSamples,
  required int legStart,
  required int legDuration,
}) {
  final searchFloor = legStart + (legDuration * _searchWindowFraction).round();
  final windowSamples = legSamples.where((s) => s.t >= searchFloor).toList();
  if (windowSamples.isEmpty) return null;

  var windowPeak = 0.0;
  for (final s in windowSamples) {
    windowPeak = max(windowPeak, _maxAbs(s));
  }
  if (windowPeak <= 0) return null;
  final elevatedThreshold = windowPeak * _elevatedFraction;

  final isSigned = legSamples.any((s) => s.min < -0.01 || s.avg < -0.01);
  int? accelSign;
  if (isSigned) {
    final accelWindowEnd = legStart + (legDuration * _accelDetectionFraction).round();
    var bestAbs = 0.0;
    for (final s in legSamples) {
      if (s.t > accelWindowEnd) break;
      final abs = _maxAbs(s);
      if (abs > bestAbs) {
        bestAbs = abs;
        accelSign = s.avg >= 0 ? 1 : -1;
      }
    }
    // Brak wyraźnego kierunku w fazie przyspieszania (np. bardzo łagodny
    // rozruch) — nie ufamy znakowi, spadamy do samej energii.
    if (bestAbs < elevatedThreshold) accelSign = null;
  }

  bool isBraking(({int t, double avg, double min, double max}) s) {
    if (accelSign == null) return _maxAbs(s) >= elevatedThreshold;
    final sampleSign = s.avg >= 0 ? 1 : -1;
    return sampleSign != accelSign && _maxAbs(s) >= elevatedThreshold;
  }

  var skippingDwell = true;
  int? onsetT;
  var belowStreak = 0;
  for (final s in legSamples.reversed) {
    if (s.t < searchFloor) break;
    final braking = isBraking(s);
    if (skippingDwell) {
      if (braking) {
        skippingDwell = false;
        onsetT = s.t;
        belowStreak = 0;
      }
      continue;
    }
    if (braking) {
      onsetT = s.t;
      belowStreak = 0;
    } else {
      belowStreak++;
      if (belowStreak >= _belowStreakToStop) break;
    }
  }
  return onsetT;
}

/// Wersja asynchroniczna — dociąga brakujące kody stacji z lokalnego
/// rozkładu (patrz ScheduleRepository.getRunWithStops) i deleguje do czystej,
/// synchronicznej [extractCandidateLegsFromResolved]. Nierozwiązywalny
/// runId (np. rozkład został zaktualizowany po tej służbie) po prostu
/// odrzuca dane potwierdzenie zamiast wywalać cały ekran promowania.
Future<List<CandidateLeg>> extractCandidateLegs({
  required List<DepartureConfirmation> confirmations,
  required List<ShiftMotionSample> samples,
  required ScheduleRepository scheduleRepository,
  required String Function(String stationCode) stationName,
}) async {
  if (samples.isEmpty || confirmations.isEmpty) return const [];

  final referenceStart = DateTime.fromMillisecondsSinceEpoch(samples.first.timestampMs);
  final runCache = <int, TrainRun?>{};
  final resolved = <({DepartureConfirmation confirmation, String? stationCode})>[];

  for (final c in confirmations) {
    TrainRun? run;
    if (runCache.containsKey(c.runId)) {
      run = runCache[c.runId];
    } else {
      try {
        run = await scheduleRepository.getRunWithStops(c.runId);
      } catch (_) {
        run = null;
      }
      runCache[c.runId] = run;
    }
    String? stationCode;
    if (run != null) {
      for (final stop in run.stopTimes) {
        if (stop.sequence == c.stopSequence) {
          stationCode = stop.stationCode;
          break;
        }
      }
    }
    resolved.add((confirmation: c, stationCode: stationCode));
  }

  return extractCandidateLegsFromResolved(
    resolved: resolved,
    samples: samples,
    referenceStart: referenceStart,
    stationName: stationName,
  );
}

/// Czysta, synchroniczna logika (bez bazy danych/Firestore) — łatwa do
/// testowania jednostkowego na syntetycznych danych. Kroki:
/// 1. Zamienia każde potwierdzenie na sekundy względem [referenceStart] i
///    SORTUJE po tej wartości — NIE ufa kolejności z repozytorium, która
///    sortuje po gołych `actualSeconds` (zawijają się o północy, więc jazda
///    nocna przekraczająca północ inaczej zostałaby błędnie posortowana).
/// 2. Przechodzi po kolejnych parach, odrzucając te, które nie wyglądają na
///    "czysty" odcinek (patrz [_maxDeltaSecondsForCleanLeg]/[_maxLegDurationSeconds]).
/// 3. Dla każdego kandydata skanuje próbki WSTECZ od końca odcinka: najpierw
///    pomija ciszę postoju na stacji docelowej (dwell), potem śledzi
///    poprzedzającą ją podwyższoną wartość (prawdziwe hamowanie) aż do jej
///    początku — patrz [_elevatedFraction]/[_belowStreakToStop].
List<CandidateLeg> extractCandidateLegsFromResolved({
  required List<({DepartureConfirmation confirmation, String? stationCode})> resolved,
  required List<ShiftMotionSample> samples,
  required DateTime referenceStart,
  required String Function(String stationCode) stationName,
}) {
  if (samples.isEmpty) return const [];

  final sampleStartMs = samples.first.timestampMs;
  final sampleTs = samples
      .map(
        (s) => (
          t: ((s.timestampMs - sampleStartMs) / 1000).round(),
          avg: s.avgMagnitude,
          min: s.minMagnitude,
          max: s.maxMagnitude,
        ),
      )
      .toList()
    ..sort((a, b) => a.t.compareTo(b.t));

  final points = <({int t, String stationCode, int deltaSeconds})>[];
  for (final r in resolved) {
    final code = r.stationCode;
    if (code == null) continue;
    points.add((
      t: wallSecondsRelativeTo(referenceStart, r.confirmation.actualSeconds),
      stationCode: code,
      deltaSeconds: r.confirmation.deltaSeconds,
    ));
  }
  points.sort((a, b) => a.t.compareTo(b.t));

  final candidates = <CandidateLeg>[];
  for (var i = 0; i < points.length - 1; i++) {
    final a = points[i];
    final b = points[i + 1];
    if (a.stationCode == b.stationCode) continue;
    if (a.deltaSeconds.abs() >= _maxDeltaSecondsForCleanLeg) continue;
    if (b.deltaSeconds.abs() >= _maxDeltaSecondsForCleanLeg) continue;

    final legDuration = b.t - a.t;
    if (legDuration <= 0 || legDuration > _maxLegDurationSeconds) continue;

    // Okno odcinka kończy się [_postConfirmationGuardSeconds] PRZED
    // potwierdzeniem odjazdu z B, nie na nim — patrz doc-comment stałej.
    final legSamples = sampleTs.where((s) => s.t >= a.t && s.t <= b.t - _postConfirmationGuardSeconds).toList();
    if (legSamples.isEmpty) continue;

    final onsetT = _findBrakingOnset(legSamples: legSamples, legStart: a.t, legDuration: legDuration);
    final rawOnsetSeconds =
        onsetT != null ? onsetT - a.t : (legDuration * _fallbackBrakingZoneFraction).round();
    // Strefa hamowania musi trwać co najmniej _minBrakingZoneSeconds — patrz
    // doc-comment tej stałej — więc jej początek nie może być bliżej końca
    // odcinka niż na tyle sekund, niezależnie co wykrył skan powyżej.
    final maxOnsetForMinimumZone = (legDuration - _minBrakingZoneSeconds).clamp(0, legDuration);
    final brakingZoneOnsetSeconds = rawOnsetSeconds.clamp(0, maxOnsetForMinimumZone);

    candidates.add(
      CandidateLeg(
        fromStationCode: a.stationCode,
        toStationCode: b.stationCode,
        fromStationName: stationName(a.stationCode),
        toStationName: stationName(b.stationCode),
        legDurationSeconds: legDuration,
        brakingZoneOnsetSeconds: brakingZoneOnsetSeconds,
      ),
    );
  }
  return candidates;
}
