import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/relief_roster.dart';
import 'package:maszynista_metra/models/roster_strike.dart';
import 'package:maszynista_metra/utils/relief_roster_merge.dart';

ReliefEntry _entry(String name, String number, {int shift = 1, String note = ''}) =>
    ReliefEntry(name: name, evidenceNumber: number, shift: shift, note: note);

void main() {
  group('ReliefEntry (F027 — tożsamość wpisu po wartości, nie po referencji)', () {
    test('wpis odczytany z dwóch snapshotów to ten sam wpis dla indexOf/remove', () {
      final map = {
        'name': 'Kowalski Jan',
        'evidenceNumber': '1234',
        'note': 'przerwy 10-12',
        'shift': 2,
        'strike': {'name': 'Nowak Jan', 'evidenceNumber': '1003', 'code': 'UW'},
      };
      // Dialog edycji trzyma obiekt z pierwszego snapshotu; w międzyczasie
      // przyszedł drugi snapshot i lista na ekranie ma już nowe obiekty.
      final fromFirstSnapshot = ReliefEntry.fromMap(map);
      final entriesFromSecondSnapshot = [
        _entry('Adamski Piotr', '1001'),
        ReliefEntry.fromMap(map),
      ];

      expect(entriesFromSecondSnapshot.indexOf(fromFirstSnapshot), 1);
      expect(entriesFromSecondSnapshot.remove(fromFirstSnapshot), isTrue);
      expect(entriesFromSecondSnapshot.map((e) => e.name), ['Adamski Piotr']);
    });

    test('wpis zmieniony w międzyczasie (inne uwagi/zmiana/skreślenie) już NIE jest tym samym wpisem', () {
      final original = _entry('Kowalski Jan', '1234', shift: 2);
      expect(original == _entry('Kowalski Jan', '1234', shift: 3), isFalse);
      expect(original == _entry('Kowalski Jan', '1234', shift: 2, note: 'x'), isFalse);
      expect(
        original ==
            original.copyWith(
              strike: () => const RosterStrike(name: 'Kowalski Jan', evidenceNumber: '1234', code: 'HDK'),
            ),
        isFalse,
      );
    });
  });

  group('applyImportedReliefStations (F035 — import nie kasuje skreśleń i uwag)', () {
    test('skreślony wpis zostaje, skreślona osoba nie wraca ze zdjęcia, zastępstwo przechodzi', () {
      // Rano na A7/II: Nowak skreślony (UW), obok wpisane zastępstwo Kowalski.
      final current = [
        ReliefStation(
          name: 'A7',
          entries: [
            ReliefEntry(
              name: 'Nowak Jan',
              evidenceNumber: '1003',
              shift: 2,
              strike: const RosterStrike(name: 'Nowak Jan', evidenceNumber: '1003', code: 'UW'),
            ),
            _entry('Kowalski Piotr', '1002', shift: 2),
          ],
        ),
      ];
      // Po południu zdjęcie tej samej papierowej płachty: model czyta
      // przekreślonego Nowaka jak zwykłe nazwisko, nie widzi dopisanego
      // ręcznie Kowalskiego... albo widzi obu.
      final result = applyImportedReliefStations(
        current: current,
        imported: [
          ReliefStation(
            name: 'A7',
            entries: [
              _entry('Nowak Jan', '1003', shift: 2),
              _entry('Kowalski Piotr', '1002', shift: 2),
            ],
          ),
        ],
      );

      final entries = result.single.entries;
      expect(entries.where((e) => e.strike != null).map((e) => e.name), ['Nowak Jan']);
      expect(entries.where((e) => e.strike == null).map((e) => e.name), ['Kowalski Piotr']);
    });

    test('uwagi (np. godziny przerw) wpisane ręcznie zostają przy tej samej osobie na tej samej zmianie', () {
      final current = [
        ReliefStation(
          name: 'A7',
          entries: [
            _entry('Kowalski Piotr', '1002', shift: 1, note: 'przerwy 9:30-11:00'),
            _entry('Lis Adam', '1009', shift: 3, note: 'od 22:30'),
          ],
        ),
      ];
      final result = applyImportedReliefStations(
        current: current,
        imported: [
          ReliefStation(
            name: 'A7',
            entries: [
              _entry('Kowalski Piotr', '1002', shift: 1),
              // Ta sama osoba, ale INNA zmiana — to nowy przydział, uwagi
              // z poprzedniej zmiany się nie przenoszą.
              _entry('Lis Adam', '1009', shift: 1),
              // Odczyt sam przyniósł uwagi — mają pierwszeństwo.
              _entry('Wilk Ewa', '1011', shift: 2, note: 'ze zdjęcia'),
            ],
          ),
        ],
      );

      final entries = result.single.entries;
      expect(entries.firstWhere((e) => e.name == 'Kowalski Piotr').note, 'przerwy 9:30-11:00');
      expect(entries.firstWhere((e) => e.name == 'Lis Adam').note, '');
      expect(entries.firstWhere((e) => e.name == 'Lis Adam').shift, 1);
      expect(entries.firstWhere((e) => e.name == 'Wilk Ewa').note, 'ze zdjęcia');
      expect(entries, hasLength(3));
    });

    test('osoba bez numeru dopasowuje się po nazwisku, nowa stacja dopisuje się w całości', () {
      final current = [
        ReliefStation(name: 'A1', entries: [_entry('Kowalski Piotr', '', note: 'uwaga')]),
      ];
      final result = applyImportedReliefStations(
        current: current,
        imported: [
          ReliefStation(name: 'A1', entries: [_entry('kowalski piotr', '')]),
          ReliefStation(name: 'A23', entries: [_entry('Nowy Jan', '2001')]),
        ],
      );
      expect(result.map((s) => s.name), ['A1', 'A23']);
      expect(result.first.entries.single.note, 'uwaga');
      expect(result.last.entries.single.name, 'Nowy Jan');
    });
  });
}
