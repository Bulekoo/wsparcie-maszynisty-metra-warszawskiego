/// Granica doby rozkładowej w sekundach od północy — ta sama godzina 3:00,
/// której używa [serviceDay] w day_type.dart. Ruch metra zaczyna się ok.
/// 4:00, więc wszystko, co ma w rozkładzie "gołą" godzinę zegarową przed
/// 3:00 (00:02, 02:31…), to jeszcze końcówka POPRZEDNIEGO dnia
/// rozkładowego, a nie początek bieżącego.
const int kServiceDayCutoffSeconds = 3 * 3600;

/// Sekundy "doby rozkładowej" dla gołej godziny zegarowej [wallSeconds].
///
/// Kursy po północy są w assets/schedules.json zapisane z małą wartością
/// startSeconds (720 = 0:12), a flaga `isNight` NIE jest wiarygodna —
/// wrześniowy import ustawiał ją tylko dla piątku/soboty i tylko poniżej
/// 2:30, więc np. kurs 00:02 w dzień powszedni albo 02:31 w piątek ma
/// isNight=false. Sortowanie i porównania "co już się zaczęło" muszą więc
/// opierać się na samej godzinie: wszystko przed 3:00 dostaje +24h, tak jak
/// [serviceDay] przesuwa datę. Flagi celowo NIE bierzemy pod uwagę — kurs
/// nocny i tak zaczyna się przed 3:00, a gdyby ktoś oznaczył nią kurs
/// startujący 23:55, przesunięcie o dobę wrzuciłoby go ZA kurs 0:12.
int serviceDaySeconds(int wallSeconds) =>
    wallSeconds < kServiceDayCutoffSeconds ? wallSeconds + 86400 : wallSeconds;

/// To samo co [serviceDaySeconds], ale jako wyrażenie SQL nad kolumną
/// `startSeconds` tabeli train_runs — do ORDER BY, żeby lista kursów obiegu
/// z SQLite była w tej samej kolejności, w jakiej jeździ się po płachcie
/// (poranny 5:00 pierwszy, nocny 0:12 ostatni).
const String kServiceDaySecondsSql =
    'CASE WHEN startSeconds < 10800 THEN startSeconds + 86400 ELSE startSeconds END';
