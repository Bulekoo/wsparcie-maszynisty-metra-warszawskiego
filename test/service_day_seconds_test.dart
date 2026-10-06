import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/utils/service_day_seconds.dart';

void main() {
  group('serviceDaySeconds', () {
    test('kurs poranny i wieczorny zostają na swojej godzinie', () {
      expect(serviceDaySeconds(5 * 3600), 5 * 3600);
      expect(serviceDaySeconds(23 * 3600 + 16 * 60), 23 * 3600 + 16 * 60);
    });

    test('kurs po północy, ale przed 3:00, to końcówka poprzedniej doby — +24h', () {
      // 00:02 — M1 powszedni obieg 5 ma taki kurs z isNight=false w danych.
      expect(serviceDaySeconds(2 * 60), 86400 + 2 * 60);
      // 02:31:15 — M1 piątek/sobota obieg 6, też bez flagi.
      expect(serviceDaySeconds(2 * 3600 + 31 * 60 + 15), 86400 + 2 * 3600 + 31 * 60 + 15);
      expect(serviceDaySeconds(kServiceDayCutoffSeconds - 1), 86400 + kServiceDayCutoffSeconds - 1);
    });

    test('granica 3:00 należy już do nowej doby', () {
      expect(serviceDaySeconds(kServiceDayCutoffSeconds), kServiceDayCutoffSeconds);
    });

    test('porządek kursów obiegu: poranny pierwszy, nocny ostatni', () {
      // Ta własność psuła zegar: kurs 00:02 sortowany po samym startSeconds
      // (albo po isNight ASC, gdy flagi brak) lądował PRZED kursem 5:23.
      final starts = [23 * 3600 + 16 * 60, 2 * 60, 5 * 3600 + 23 * 60, 14 * 3600];
      starts.sort((a, b) => serviceDaySeconds(a).compareTo(serviceDaySeconds(b)));
      expect(starts, [5 * 3600 + 23 * 60, 14 * 3600, 23 * 3600 + 16 * 60, 2 * 60]);
    });

    test('wyrażenie SQL ma tę samą semantykę co funkcja', () {
      // Nie uruchamiamy SQLite w testach, ale pilnujemy, żeby próg i
      // przesunięcie w SQL nie rozjechały się z kodem Darta.
      expect(kServiceDaySecondsSql, contains('startSeconds < $kServiceDayCutoffSeconds'));
      expect(kServiceDaySecondsSql, contains('startSeconds + 86400'));
    });
  });
}
