import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/relief_break.dart';
import 'package:maszynista_metra/models/relief_roster.dart';
import 'package:maszynista_metra/models/roster_strike.dart';
import 'package:maszynista_metra/services/relief_roster_reserve_adapter.dart';

ReliefRoster _roster(List<ReliefStation> stations) =>
    ReliefRoster(line: 'M1', date: '2026-10-07', stations: stations);

void main() {
  test('F004: skreślony wpis (urlop na żądanie) nie trafia do puli, tylko jego zastępstwo', () {
    // Płachta po "Skreśl i zastąp": stary wpis zostaje jako zapis
    // historyczny (strike != null), obok niego nowy wpis z zastępstwem.
    final roster = _roster([
      ReliefStation(
        name: 'A7',
        entries: [
          ReliefEntry(
            name: 'Nowak',
            evidenceNumber: '1001',
            shift: 1,
            strike: const RosterStrike(name: 'Nowak', evidenceNumber: '1001', code: 'UW'),
          ),
          ReliefEntry(name: 'Kowalski', evidenceNumber: '1002', shift: 1),
        ],
      ),
    ]);

    final result = reservesFromRoster(roster, shift: 1);

    expect(result.reserves.map((r) => r.name), equals(['Kowalski']));
    expect(result.reserves.single.station, BreakStation.a7);
    expect(result.warnings, isEmpty);
  });

  test('wpisy bez skreślenia, z właściwej zmiany, wchodzą do puli w kolejności z Płachty', () {
    final roster = _roster([
      ReliefStation(
        name: 'A1',
        entries: [
          ReliefEntry(name: 'Pierwszy', evidenceNumber: '1', shift: 1),
          ReliefEntry(name: 'Druga zmiana', evidenceNumber: '2', shift: 2),
          ReliefEntry(name: 'Drugi', shift: 1),
        ],
      ),
    ]);

    final result = reservesFromRoster(roster, shift: 1);

    expect(result.reserves.map((r) => r.name), equals(['Pierwszy', 'Drugi']));
    expect(result.reserves.first.id, 'ev:1');
    // Bez numeru ewidencyjnego id musi być nadal stabilne i unikalne w obrębie stacji.
    expect(result.reserves.last.id, 'nm:A1:Drugi');
  });
}
