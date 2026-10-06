import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/data/reseed_id_map.dart';

void main() {
  String key(String obieg, int? start, {String day = 'piatek'}) => ReseedIdMap.runKey(
        lineName: 'M1',
        dayType: day,
        obiegNumber: obieg,
        startSeconds: start,
      );

  test('ten sam kurs po zasiewie dostaje stare id, nowy kurs — brak', () {
    final map = ReseedIdMap();
    map.remember(key('3', 7500), 41);
    map.remember(key('S23', 4 * 3600), 42);

    expect(map.take(key('3', 7500)), 41);
    expect(map.take(key('S23', 4 * 3600)), 42);
    // kurs, którego wcześniej nie było (np. dodany w poprawce rozkładu)
    expect(map.take(key('S23', 5 * 3600)), isNull);
    // raz zdjęte id nie wraca
    expect(map.take(key('3', 7500)), isNull);
    expect(map.isEmpty, isTrue);
  });

  test('klucz rozróżnia linię, typ dnia, obieg i godzinę startu', () {
    final map = ReseedIdMap();
    map.remember(key('3', 7500), 1);
    expect(map.take(key('3', 7500, day: 'sobota')), isNull);
    expect(map.take(key('4', 7500)), isNull);
    expect(map.take(key('3', 7501)), isNull);
    expect(map.take(key('3', 7500)), 1);
  });

  test('duplikaty klucza dostają id w kolejności zapamiętania', () {
    final map = ReseedIdMap();
    map.remember(key('7', 300), 10);
    map.remember(key('7', 300), 11);
    expect(map.take(key('7', 300)), 10);
    expect(map.take(key('7', 300)), 11);
    expect(map.take(key('7', 300)), isNull);
  });

  test('kurs bez godziny startu też ma stabilny klucz', () {
    final map = ReseedIdMap();
    map.remember(key('D14', null), 5);
    expect(map.take(key('D14', null)), 5);
  });
}
