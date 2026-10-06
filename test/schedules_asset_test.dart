import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('assets/schedules.json wczytuje się i ma oczekiwaną strukturę', () async {
    final raw = await rootBundle.loadString('assets/schedules.json');
    final data = json.decode(raw) as Map<String, dynamic>;

    final stations = data['stations'] as Map<String, dynamic>;
    expect(stations['M1'], hasLength(21));
    expect(stations['M2'], hasLength(18));

    final runs = data['runs'] as Map<String, dynamic>;
    for (final line in ['M1', 'M2']) {
      final lineRuns = runs[line] as Map<String, dynamic>;
      for (final dayType in ['powszedni', 'piatek', 'sobota', 'niedziela']) {
        expect(lineRuns[dayType], isNotNull, reason: '$line/$dayType powinien istnieć');
        expect(lineRuns[dayType], isNotEmpty, reason: '$line/$dayType nie powinien być pusty');
      }
    }

    final m1Piatek = (runs['M1'] as Map<String, dynamic>)['piatek'] as List;
    final nightRuns = m1Piatek.where((r) => (r as Map<String, dynamic>)['isNight'] == true);
    expect(nightRuns, isNotEmpty, reason: 'piątek M1 powinien zawierać kursy nocne');

    for (final run in m1Piatek) {
      final stops = (run as Map<String, dynamic>)['stops'] as List;
      for (final stop in stops) {
        final s = stop as Map<String, dynamic>;
        expect(s.containsKey('seconds') || s.containsKey('note'), isTrue);
        expect(s.containsKey('estimated'), isTrue);
      }
    }

    final m1Powszedni = (runs['M1'] as Map<String, dynamic>)['powszedni'] as List;
    final daytimeRun = m1Powszedni.first as Map<String, dynamic>;
    final daytimeStops = daytimeRun['stops'] as List;
    expect(
      daytimeStops.length,
      greaterThan(11),
      reason: 'rozkład dzienny powinien być rozbity na pełne stacje, nie tylko punkty kontrolne',
    );
    final hasEstimated = daytimeStops.any((s) => (s as Map<String, dynamic>)['estimated'] == true);
    expect(hasEstimated, isTrue, reason: 'powinny istnieć interpolowane przystanki pośrednie');
  });

  test('żaden kurs nie ma czasów cofających się o więcej niż 5 minut', () async {
    // Tripwire na import rozkładu: wrześniowy import przeniósł z arkusza
    // przewoźnika trzy kursy nocne M1 piątek (ob. 3/4/6) z czasami
    // A5=09:32, A6=16:53, A7=00:13 po A4=02:11 — zegar punktualności
    // pokazywał maszyniście absurdy. Tolerancja 5 minut, bo kilka kursów
    // "M/S" (wyjazd z STP w trasę) ma w ORYGINALNYM arkuszu A5 o minutę
    // wcześniej niż A4 — to prawdziwe dane, nie błąd parsera. Przejście
    // przez północ (duży skok wstecz, > 20 h) jest dozwolone.
    final raw = await rootBundle.loadString('assets/schedules.json');
    final data = json.decode(raw) as Map<String, dynamic>;
    final runs = data['runs'] as Map<String, dynamic>;
    final problems = <String>[];
    for (final line in runs.keys) {
      final lineRuns = runs[line] as Map<String, dynamic>;
      for (final dayType in lineRuns.keys) {
        for (final run in lineRuns[dayType] as List) {
          final r = run as Map<String, dynamic>;
          int? prev;
          String? prevCode;
          for (final stop in r['stops'] as List) {
            final s = stop as Map<String, dynamic>;
            final sec = s['seconds'] as int?;
            if (sec == null) continue;
            if (prev != null) {
              final back = prev - sec;
              if (back > 5 * 60 && back < 20 * 3600) {
                problems.add('$line/$dayType ob. ${r['obieg']}: $prevCode=$prev -> ${s['stationCode']}=$sec');
              }
            }
            prev = sec;
            prevCode = s['stationCode'] as String;
          }
        }
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('kurs startujący po północy (przed 3:00) to końcówka doby — nie początek listy obiegu', () async {
    // Dokumentuje stan danych, na którym opiera się service_day_seconds.dart:
    // flaga isNight NIE jest wiarygodna (dni powszednie i niedziele nie
    // mają jej wcale), więc kod nie może po niej sortować. Gdyby ktoś
    // kiedyś naprawił flagi w danych, ten test po prostu przestanie mieć
    // co liczyć — i to w porządku.
    final raw = await rootBundle.loadString('assets/schedules.json');
    final data = json.decode(raw) as Map<String, dynamic>;
    final runs = data['runs'] as Map<String, dynamic>;
    var afterMidnight = 0;
    var afterMidnightUnflagged = 0;
    for (final line in runs.keys) {
      final lineRuns = runs[line] as Map<String, dynamic>;
      for (final dayType in lineRuns.keys) {
        for (final run in lineRuns[dayType] as List) {
          final r = run as Map<String, dynamic>;
          final first = (r['stops'] as List)
              .map((s) => (s as Map<String, dynamic>)['seconds'] as int?)
              .firstWhere((s) => s != null, orElse: () => null);
          if (first == null) continue;
          if (first < 3 * 3600) {
            afterMidnight++;
            if (r['isNight'] != true) afterMidnightUnflagged++;
          }
          // Żaden kurs oznaczony jako nocny nie startuje po 3:00 — inaczej
          // porządek "po godzinie" i "po fladze" by się rozjechały.
          if (r['isNight'] == true) expect(first, lessThan(3 * 3600), reason: '$line/$dayType ob. ${r['obieg']}');
        }
      }
    }
    expect(afterMidnight, greaterThan(0));
    // ignore: avoid_print
    print('kursów po północy: $afterMidnight, w tym bez flagi isNight: $afterMidnightUnflagged');
  });
}
