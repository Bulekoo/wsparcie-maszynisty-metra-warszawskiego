import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/models/departure_confirmation.dart';
import 'package:maszynista_metra/models/shift_motion_sample.dart';
import 'package:maszynista_metra/utils/reference_profile_extraction.dart';

DepartureConfirmation _conf({
  int runId = 1,
  int stopSequence = 1,
  required int actualSeconds,
  int deltaSeconds = 10,
}) => DepartureConfirmation(
      runId: runId,
      stopSequence: stopSequence,
      confirmationDate: '2026-01-01',
      actualSeconds: actualSeconds,
      deltaSeconds: deltaSeconds,
    );

({DepartureConfirmation confirmation, String? stationCode}) _point({
  required int actualSeconds,
  required String? stationCode,
  int deltaSeconds = 10,
}) => (confirmation: _conf(actualSeconds: actualSeconds, deltaSeconds: deltaSeconds), stationCode: stationCode);

ShiftMotionSample _sample(int baseMs, int t, double value) => ShiftMotionSample(
      shiftId: 's1',
      timestampMs: baseMs + t * 1000,
      avgMagnitude: value,
      minMagnitude: value,
      maxMagnitude: value,
    );

String _stationName(String code) => code;

void main() {
  final referenceStart = DateTime(2026, 1, 1, 20, 0, 0);
  final baseMs = referenceStart.millisecondsSinceEpoch;

  // Wspólny "czysty" przebieg dwóch odcinków w obie strony:
  // A1 (t=0) -> A4 (t=200) -> A1 (t=400), z realistycznym kształtem
  // przyspieszenie/wybieg/hamowanie na każdym odcinku. Strefa hamowania
  // zaczyna się na obu odcinkach 30s przed dotarciem (offset 170 / 370).
  List<ShiftMotionSample> buildCleanTwoLegTrace({bool withNoiseDip = false}) {
    final samples = <ShiftMotionSample>[];
    void addRange(int fromT, int toT, double value) {
      for (var t = fromT; t <= toT; t += 2) {
        samples.add(_sample(baseMs, t, value));
      }
    }

    addRange(0, 14, 1.0); // przyspieszenie z A1
    addRange(16, 168, 0.08); // wybieg
    addRange(170, 194, 1.0); // hamowanie do A4
    if (withNoiseDip) {
      samples.removeWhere((s) => (s.timestampMs - baseMs) ~/ 1000 == 182);
      samples.add(_sample(baseMs, 182, 0.05)); // pojedynczy szum w środku hamowania
    }
    addRange(196, 200, 0.05); // postój na A4

    addRange(202, 214, 1.0); // przyspieszenie z A4 (od 202, nie 200 — 200 to już koszyk postoju powyżej)
    addRange(216, 368, 0.08); // wybieg
    addRange(370, 394, 1.0); // hamowanie do A1
    addRange(396, 400, 0.05); // postój na A1

    samples.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    return samples;
  }

  test('czysty przejazd tam i z powrotem daje 2 kandydatów z poprawnym czasem i strefą hamowania', () {
    final resolved = [
      _point(actualSeconds: 72000, stationCode: 'A1'), // 20:00:00, t=0
      _point(actualSeconds: 72200, stationCode: 'A4'), // 20:03:20, t=200
      _point(actualSeconds: 72400, stationCode: 'A1'), // 20:06:40, t=400
    ];
    final samples = buildCleanTwoLegTrace();

    final candidates = extractCandidateLegsFromResolved(
      resolved: resolved,
      samples: samples,
      referenceStart: referenceStart,
      stationName: _stationName,
    );

    expect(candidates, hasLength(2));
    expect(candidates[0].fromStationCode, 'A1');
    expect(candidates[0].toStationCode, 'A4');
    expect(candidates[0].legDurationSeconds, 200);
    expect(candidates[0].brakingZoneOnsetSeconds, 170);

    expect(candidates[1].fromStationCode, 'A4');
    expect(candidates[1].toStationCode, 'A1');
    expect(candidates[1].legDurationSeconds, 200);
    expect(candidates[1].brakingZoneOnsetSeconds, 170);
  });

  test('hamowanie SŁABSZE niż przyspieszenie wciąż zostaje wykryte (próg liczony od szczytu okna, nie całego odcinka)', () {
    // Regresja na realny zgłoszony błąd: gdy próg liczono od szczytu CAŁEGO
    // odcinka (zdominowanego przez mocniejsze przyspieszenie), słabsze
    // hamowanie nigdy go nie przekraczało i algorytm zawsze spadał do
    // awaryjnych 85% odcinka — czyli praktycznie tuż przed przyjazdem.
    final resolved = [
      _point(actualSeconds: 72000, stationCode: 'A1'),
      _point(actualSeconds: 72200, stationCode: 'A4'),
    ];
    final samples = <ShiftMotionSample>[];
    void addRange(int fromT, int toT, double value) {
      for (var t = fromT; t <= toT; t += 2) {
        samples.add(_sample(baseMs, t, value));
      }
    }

    addRange(0, 14, 1.5); // mocne przyspieszenie
    addRange(16, 148, 0.08); // wybieg
    addRange(150, 194, 0.5); // wyraźnie słabsze hamowanie
    addRange(196, 200, 0.05); // postój

    final candidates = extractCandidateLegsFromResolved(
      resolved: resolved,
      samples: samples,
      referenceStart: referenceStart,
      stationName: _stationName,
    );

    expect(candidates, hasLength(1));
    // Prawdziwy początek hamowania to 150; stary błąd dawałby awaryjne 170
    // (0.85 * 200) — te dwie wartości muszą się różnić, żeby test miał sens.
    expect(candidates.first.brakingZoneOnsetSeconds, 150);
  });

  test('na danych ZE ZNAKIEM przypadkowy szarpnięcia w kierunku przyspieszania nie mylony jest z hamowaniem', () {
    // Regresja na uwagę: nie wolno zakładać z góry, że przyspieszanie jest
    // "na plusie" (bywa na minusie, zależnie od montażu telefonu) — znak
    // przyspieszania trzeba wyznaczyć z samego nagrania. Tu przyspieszanie
    // jest UJEMNE. Scenariusz: prawdziwe hamowanie (dodatnie, przeciwny
    // znak) kończy się dużo wcześniej niż koniec odcinka, a tuż przed
    // przyjazdem jest jeszcze przypadkowe szarpnięcie W TYM SAMYM kierunku
    // co przyspieszanie (ujemne) — np. drobna korekta. Samo progowanie po
    // energii (bez znaku) złapałoby TO szarpnięcie jako "koniec strefy
    // hamowania", bo jest bliżej przyjazdu; ze znakiem — poprawnie je pomija
    // (zły kierunek) i znajduje prawdziwy początek hamowania wcześniej.
    final resolved = [
      _point(actualSeconds: 72000, stationCode: 'A1'),
      _point(actualSeconds: 72200, stationCode: 'A4'),
    ];
    final samples = <ShiftMotionSample>[];
    void addRange(int fromT, int toT, double value) {
      for (var t = fromT; t <= toT; t += 2) {
        samples.add(_sample(baseMs, t, value));
      }
    }

    addRange(0, 14, -1.0); // przyspieszenie — UJEMNE
    addRange(16, 100, 0.02); // wybieg
    addRange(102, 130, 0.7); // prawdziwe hamowanie — DODATNIE (przeciwny znak)
    addRange(132, 160, 0.02); // cisza między hamowaniem a przypadkowym szarpnięciem
    addRange(162, 180, -0.6); // przypadkowe szarpnięcie w kierunku PRZYSPIESZANIA (ujemne)
    addRange(182, 200, 0.02); // postój

    final candidates = extractCandidateLegsFromResolved(
      resolved: resolved,
      samples: samples,
      referenceStart: referenceStart,
      stationName: _stationName,
    );

    expect(candidates, hasLength(1));
    expect(candidates.first.brakingZoneOnsetSeconds, 102);
  });

  test('strefa hamowania nie może być krótsza niż 30s, nawet jeśli skan znajdzie krótszą', () {
    // Regresja na realnie zgłoszony błąd: wykryty (albo awaryjny) początek
    // hamowania tuż przed samym końcem odcinka (np. 8s) nie odpowiada
    // realnemu czasowi hamowania do przystanku — twardy dolny limit
    // wymusza co najmniej 30s, niezależnie od tego co wyszło ze skanu.
    final resolved = [
      _point(actualSeconds: 72000, stationCode: 'A1'),
      _point(actualSeconds: 72100, stationCode: 'A4'), // legDuration = 100
    ];
    final samples = <ShiftMotionSample>[];
    void addRange(int fromT, int toT, double value) {
      for (var t = fromT; t <= toT; t += 2) {
        samples.add(_sample(baseMs, t, value));
      }
    }

    addRange(0, 14, 1.0); // przyspieszenie
    addRange(16, 90, 0.05); // wybieg — cichy aż do samego końca
    addRange(92, 100, 1.0); // "hamowanie" wykryte dopiero na ostatnie 8s

    final candidates = extractCandidateLegsFromResolved(
      resolved: resolved,
      samples: samples,
      referenceStart: referenceStart,
      stationName: _stationName,
    );

    expect(candidates, hasLength(1));
    // Skan znalazłby 92 (8s przed końcem) — limit ścina to do 100-30=70.
    expect(candidates.first.brakingZoneOnsetSeconds, 70);
  });

  test('odcinek z opóźnieniem/wyprzedzeniem >= 120s zostaje wykluczony', () {
    final resolved = [
      _point(actualSeconds: 72000, stationCode: 'A1', deltaSeconds: 10),
      _point(actualSeconds: 72100, stationCode: 'A4', deltaSeconds: 10),
      _point(actualSeconds: 72250, stationCode: 'A7', deltaSeconds: 200), // niepunktualny koniec
    ];
    final samples = [
      for (var t = 0; t <= 100; t += 2) _sample(baseMs, t, t < 20 || t > 80 ? 1.0 : 0.08),
    ];

    final candidates = extractCandidateLegsFromResolved(
      resolved: resolved,
      samples: samples,
      referenceStart: referenceStart,
      stationName: _stationName,
    );

    expect(candidates, hasLength(1));
    expect(candidates.first.fromStationCode, 'A1');
    expect(candidates.first.toStationCode, 'A4');
  });

  test('pojedynczy szum w środku hamowania nie ucina wstecznego skanu (tolerancja 2 koszyków)', () {
    final resolved = [
      _point(actualSeconds: 72000, stationCode: 'A1'),
      _point(actualSeconds: 72200, stationCode: 'A4'),
      _point(actualSeconds: 72400, stationCode: 'A1'),
    ];
    final samples = buildCleanTwoLegTrace(withNoiseDip: true);

    final candidates = extractCandidateLegsFromResolved(
      resolved: resolved,
      samples: samples,
      referenceStart: referenceStart,
      stationName: _stationName,
    );

    expect(candidates.first.brakingZoneOnsetSeconds, 170);
  });

  test('przejazd przez północ poprawnie sortuje potwierdzenia mimo kolejności z repozytorium', () {
    // Służba zaczyna się o 23:50 — repozytorium sortuje po gołym
    // actualSeconds (zawija się o północy), więc "potwierdzenia" trafiają
    // tu w BŁĘDNEJ kolejności chronologicznej (B, C, A zamiast A, B, C).
    final lateStart = DateTime(2026, 1, 1, 23, 50, 0);
    final lateBaseMs = lateStart.millisecondsSinceEpoch;
    final resolved = [
      _point(actualSeconds: 200, stationCode: 'A4'), // 00:03:20 następnej doby
      _point(actualSeconds: 500, stationCode: 'A7'), // 00:08:20
      _point(actualSeconds: 85800, stationCode: 'A1'), // 23:50:00 (start)
    ];
    final samples = [
      for (var t = 0; t <= 1100; t += 100) _sample(lateBaseMs, t, 0.5),
    ];

    final candidates = extractCandidateLegsFromResolved(
      resolved: resolved,
      samples: samples,
      referenceStart: lateStart,
      stationName: _stationName,
    );

    expect(candidates, hasLength(2));
    expect(candidates[0].fromStationCode, 'A1');
    expect(candidates[0].toStationCode, 'A4');
    expect(candidates[1].fromStationCode, 'A4');
    expect(candidates[1].toStationCode, 'A7');
  });

  test('potwierdzenie z nierozwiązanym kodem stacji (null) jest pomijane bez wyjątku', () {
    final resolved = [
      _point(actualSeconds: 72000, stationCode: 'A1'),
      _point(actualSeconds: 72200, stationCode: null), // np. nieistniejący już runId
      _point(actualSeconds: 72400, stationCode: 'A7'),
    ];
    final samples = [
      for (var t = 0; t <= 400; t += 20) _sample(baseMs, t, 0.5),
    ];

    final candidates = extractCandidateLegsFromResolved(
      resolved: resolved,
      samples: samples,
      referenceStart: referenceStart,
      stationName: _stationName,
    );

    expect(candidates, hasLength(1));
    expect(candidates.first.fromStationCode, 'A1');
    expect(candidates.first.toStationCode, 'A7');
  });

  test('pusta lista próbek daje pustą listę kandydatów bez wyjątku', () {
    final resolved = [
      _point(actualSeconds: 72000, stationCode: 'A1'),
      _point(actualSeconds: 72200, stationCode: 'A4'),
    ];

    final candidates = extractCandidateLegsFromResolved(
      resolved: resolved,
      samples: const [],
      referenceStart: referenceStart,
      stationName: _stationName,
    );

    expect(candidates, isEmpty);
  });

  test('przyspieszenie odjazdu z B zaczynające się w koszyku potwierdzenia nie jest brane za hamowanie', () {
    // Regresja: potwierdzenie odjazdu następuje już PO ruszeniu składu, więc
    // koszyk o t == b.t zawiera przyspieszenie odjazdu z B. W trybie magnitude
    // (bez znaku) skan wsteczny brał go za pierwszy koszyk "hamowania", dwa
    // koszyki postoju kończyły skan i realne hamowanie (150–194) w ogóle nie
    // było wykrywane — strefa spadała do klamry legDuration-30 = 170.
    final resolved = [
      _point(actualSeconds: 72000, stationCode: 'A1'),
      _point(actualSeconds: 72200, stationCode: 'A4'), // potwierdzenie w t=200
    ];
    final samples = <ShiftMotionSample>[];
    void addRange(int fromT, int toT, double value) {
      for (var t = fromT; t <= toT; t += 2) {
        samples.add(_sample(baseMs, t, value));
      }
    }

    addRange(0, 14, 1.0); // przyspieszenie z A1
    addRange(16, 148, 0.08); // wybieg
    addRange(150, 194, 1.0); // prawdziwe hamowanie do A4
    addRange(196, 198, 0.05); // krótki postój na A4
    addRange(200, 214, 1.0); // odjazd z A4 — zaczyna się DOKŁADNIE w koszyku potwierdzenia

    final candidates = extractCandidateLegsFromResolved(
      resolved: resolved,
      samples: samples,
      referenceStart: referenceStart,
      stationName: _stationName,
    );

    expect(candidates, hasLength(1));
    expect(candidates.first.legDurationSeconds, 200);
    expect(candidates.first.brakingZoneOnsetSeconds, 150);
  });
}
