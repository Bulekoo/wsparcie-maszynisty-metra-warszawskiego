import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/break_option.dart';
import 'package:maszynista_metra/utils/break_stations.dart';

void main() {
  late Map<String, dynamic> stationsByLine;

  setUpAll(() {
    final raw = File('assets/schedules.json').readAsStringSync();
    final data = json.decode(raw) as Map<String, dynamic>;
    stationsByLine = data['stations'] as Map<String, dynamic>;
  });

  test('każdy kod stacji w kBreakStationsByLine istnieje naprawdę w schedules.json', () {
    for (final lineEntry in kBreakStationsByLine.entries) {
      final realCodes = (stationsByLine[lineEntry.key] as List)
          .map((s) => (s as Map<String, dynamic>)['code'] as String)
          .toSet();
      for (final code in lineEntry.value.keys) {
        expect(realCodes.contains(code), isTrue, reason: '${lineEntry.key}/$code');
      }
    }
  });

  test('krańce (Kabaty/Młociny/Bemowo/Bródno) mają tylko koło i dwa koła', () {
    for (final code in ['A1', 'A23', 'C4', 'C21']) {
      final options = breakOptionsFor(code.startsWith('A') ? 'M1' : 'M2', code);
      expect(options, hasLength(2));
      expect(options.whereType<KoloBreakOption>().map((o) => o.halfKoloUnits).toSet(), {2, 4});
    }
  });

  test('stacje standardowe (Politechnika/Centrum/Rondo Daszyńskiego/Stadion/Dworzec Wileński) mają pełen zestaw', () {
    for (final entry in [('M1', 'A11'), ('M1', 'A13'), ('M2', 'C9'), ('M2', 'C14'), ('M2', 'C15')]) {
      final options = breakOptionsFor(entry.$1, entry.$2);
      expect(options, hasLength(4));
      expect(options.whereType<KoloBreakOption>().map((o) => o.halfKoloUnits).toSet(), {1, 2, 3, 4});
    }
  });

  test('Centrum jest oznaczone jako rzadkie, pozostałe standardowe stacje nie', () {
    expect(isRareBreakStation('M1', 'A13'), isTrue);
    for (final entry in [('M1', 'A11'), ('M2', 'C9'), ('M2', 'C14'), ('M2', 'C15')]) {
      expect(isRareBreakStation(entry.$1, entry.$2), isFalse);
    }
  });

  test('stacje blisko krańca mają szczeniak+godzina wskazujące na poprawne krańce', () {
    final expectations = {
      ('M1', 'A7'): ('A1', 'A23'), // Wilanowska: blisko Kabat, daleko Młociny
      ('M1', 'A18'): ('A23', 'A1'), // Plac Wilsona: blisko Młocin, daleko Kabat
      ('M2', 'C6'): ('C4', 'C21'), // Ks. Janusza: blisko Bemowa, daleko Bródna
      ('M2', 'C19'): ('C21', 'C4'), // Trocka: blisko Bródna, daleko Bemowa
    };
    for (final entry in expectations.entries) {
      final options = breakOptionsFor(entry.key.$1, entry.key.$2);
      final terminusOptions = options.whereType<TerminusRoundTripBreakOption>().toList();
      expect(terminusOptions, hasLength(2));
      final codes = terminusOptions.map((o) => o.terminusStationCode).toSet();
      expect(codes, {entry.value.$1, entry.value.$2});
      expect(options.whereType<KoloBreakOption>().map((o) => o.halfKoloUnits).toSet(), {2, 4});
    }
  });

  test('żadna inna stacja nie ma żadnych opcji przerwy', () {
    for (final lineEntry in stationsByLine.entries) {
      final line = lineEntry.key;
      for (final station in lineEntry.value as List) {
        final code = (station as Map<String, dynamic>)['code'] as String;
        if (kBreakStationsByLine[line]?.containsKey(code) ?? false) continue;
        expect(breakOptionsFor(line, code), isEmpty, reason: '$line/$code');
      }
    }
  });

  test('dokładnie 13 stacji ma jakiekolwiek opcje przerwy (6 na M1, 7 na M2)', () {
    expect(kBreakStationsByLine['M1'], hasLength(6));
    expect(kBreakStationsByLine['M2'], hasLength(7));
  });
}
