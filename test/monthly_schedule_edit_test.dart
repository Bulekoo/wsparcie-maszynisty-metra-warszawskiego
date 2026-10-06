import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/monthly_schedule.dart';
import 'package:maszynista_metra/models/monthly_schedule_edit.dart';
import 'package:maszynista_metra/services/monthly_schedule_sync_service.dart';

const _line = 'M1';
const _year = 2026;
const _month = 10;

const _wolne = GrafikCell(dayOffType: GrafikDayOffType.wolne);
const _zmiana1 = GrafikCell(text: '1');
const _zmiana2 = GrafikCell(text: '2/A1');

/// Grafik, jaki inny instruktor zdążył już zapisać na serwerze: drużyna I z
/// dwiema osobami (Kowalski ma wpisy 1. i 2. dnia) oraz rezerwa A01.
MonthlySchedule _serverSchedule() => const MonthlySchedule(
      line: _line,
      year: _year,
      month: _month,
      sections: [
        GrafikSection(
          id: 'I',
          label: 'Drużyna I',
          people: [
            GrafikPerson(id: 'p1', name: 'Kowalski Jan', cellsByDay: {1: _zmiana1, 2: _wolne}),
            GrafikPerson(id: 'p2', name: 'Nowak Piotr', cellsByDay: {1: _zmiana2}),
          ],
        ),
        GrafikSection(
          id: 'reserve_rezerwa_a01',
          label: 'Rezerwa A01',
          isReserve: true,
          people: [GrafikPerson(id: 'r1', name: 'Zieliński Marek')],
        ),
      ],
      hourLegend: {'1': '5:00-13:00'},
    );

GrafikPerson _person(MonthlySchedule s, String sectionId, String personId) =>
    s.sections.firstWhere((x) => x.id == sectionId).people.firstWhere((p) => p.id == personId);

void main() {
  group('MonthlyScheduleEdit.apply — czyste nakładanie zmiany na aktualny dokument', () {
    test('GrafikCellEdit zmienia tylko jedną komórkę, reszta dokumentu nietknięta', () {
      final result = const GrafikCellEdit(sectionId: 'I', personId: 'p1', day: 3, cell: _zmiana2)
          .apply(_serverSchedule());

      final p1 = _person(result, 'I', 'p1');
      expect(p1.cellsByDay[3]?.text, '2/A1');
      expect(p1.cellsByDay[1]?.text, '1');
      expect(p1.cellsByDay[2]?.dayOffType, GrafikDayOffType.wolne);
      expect(_person(result, 'I', 'p2').cellsByDay[1]?.text, '2/A1');
      expect(result.sections.map((s) => s.id), ['I', 'reserve_rezerwa_a01']);
      expect(result.hourLegend, {'1': '5:00-13:00'});
    });

    test('GrafikCellEdit z pustą komórką czyści dzień, a nieistniejącej osoby nie wskrzesza', () {
      final cleared = const GrafikCellEdit(sectionId: 'I', personId: 'p1', day: 2, cell: GrafikCell())
          .apply(_serverSchedule());
      expect(_person(cleared, 'I', 'p1').cellsByDay.containsKey(2), isFalse);

      final ghost = const GrafikCellEdit(sectionId: 'I', personId: 'usuniety', day: 2, cell: _zmiana1)
          .apply(_serverSchedule());
      expect(ghost.sections.first.people.map((p) => p.id), ['p1', 'p2']);
    });

    test('GrafikPersonUpsert dopisuje osobę do istniejącej sekcji, nie kasując innych', () {
      final result = const GrafikPersonUpsert(
        section: GrafikSection(id: 'I', label: 'Drużyna I'),
        person: GrafikPerson(id: 'p3', name: 'Wiśniewski Adam'),
      ).apply(_serverSchedule());

      expect(result.sections.first.people.map((p) => p.id), ['p1', 'p2', 'p3']);
      expect(_person(result, 'I', 'p1').cellsByDay[1]?.text, '1');
    });

    test('GrafikPersonUpsert zakłada sekcję drużyny, której jeszcze nie ma w dokumencie', () {
      final result = const GrafikPersonUpsert(
        section: GrafikSection(id: 'V', label: 'Drużyna V'),
        person: GrafikPerson(id: 'p9', name: 'Lewandowski Tomasz'),
      ).apply(_serverSchedule());

      expect(result.sections.map((s) => s.id), ['I', 'reserve_rezerwa_a01', 'V']);
      final v = result.sections.last;
      expect(v.label, 'Drużyna V');
      expect(v.isReserve, isFalse);
      expect(v.people.single.name, 'Lewandowski Tomasz');
    });

    test('GrafikPersonRemoval usuwa tylko wskazaną osobę', () {
      final result = const GrafikPersonRemoval(sectionId: 'I', personId: 'p1').apply(_serverSchedule());
      expect(result.sections.first.people.map((p) => p.id), ['p2']);
      expect(result.sections.last.people, hasLength(1));
    });

    test('GrafikSectionAdd nie nadpisuje grupy dodanej równolegle przez kogoś innego', () {
      final result = const GrafikSectionAdd(
        GrafikSection(id: 'reserve_rezerwa_a01', label: 'Rezerwa A01', isReserve: true),
      ).apply(_serverSchedule());
      expect(result.sections.last.people.map((p) => p.name), ['Zieliński Marek']);

      final added = const GrafikSectionAdd(
        GrafikSection(id: 'reserve_1_pm5', label: '1/PM5', isReserve: true),
      ).apply(_serverSchedule());
      expect(added.sections.map((s) => s.id), ['I', 'reserve_rezerwa_a01', 'reserve_1_pm5']);
    });

    test('GrafikSectionRemoval i GrafikLegendEdit dotykają tylko swojego pola', () {
      final removed = const GrafikSectionRemoval('reserve_rezerwa_a01').apply(_serverSchedule());
      expect(removed.sections.map((s) => s.id), ['I']);
      expect(removed.hourLegend, {'1': '5:00-13:00'});

      final legend = const GrafikLegendEdit({'1': '5:00-13:00', '2/A1': '13:00-21:00'}).apply(_serverSchedule());
      expect(legend.hourLegend, hasLength(2));
      expect(legend.sections, hasLength(2));
    });
  });

  group('MonthlyScheduleSyncService.applyEdit — transakcja na aktualnym dokumencie (F029)', () {
    test('edycja z przestarzałej kopii nie kasuje komórki wpisanej równolegle', () async {
      final firestore = FakeFirebaseFirestore();
      final sync = MonthlyScheduleSyncService(firestore: firestore);
      await sync.save(_serverSchedule());

      // Instruktor A (inne urządzenie) wpisuje Nowakowi dzień 5.
      await sync.applyEdit(
        line: _line,
        year: _year,
        month: _month,
        edit: const GrafikCellEdit(sectionId: 'I', personId: 'p2', day: 5, cell: _zmiana1),
      );
      // Instruktor B, który tego nie widział, wpisuje Kowalskiemu dzień 6.
      await sync.applyEdit(
        line: _line,
        year: _year,
        month: _month,
        edit: const GrafikCellEdit(sectionId: 'I', personId: 'p1', day: 6, cell: _wolne),
      );

      final stored = (await sync.get(line: _line, year: _year, month: _month))!;
      expect(_person(stored, 'I', 'p2').cellsByDay[5]?.text, '1');
      expect(_person(stored, 'I', 'p1').cellsByDay[6]?.dayOffType, GrafikDayOffType.wolne);
      expect(_person(stored, 'I', 'p1').cellsByDay[1]?.text, '1');
    });

    test('pierwsza edycja miesiąca bez dokumentu tworzy go z właściwym kluczem', () async {
      final firestore = FakeFirebaseFirestore();
      final sync = MonthlyScheduleSyncService(firestore: firestore);

      await sync.applyEdit(
        line: _line,
        year: _year,
        month: _month,
        edit: const GrafikPersonUpsert(
          section: GrafikSection(id: 'I', label: 'Drużyna I'),
          person: GrafikPerson(id: 'p1', name: 'Kowalski Jan'),
        ),
      );

      final stored = await sync.get(line: _line, year: _year, month: _month);
      expect(stored, isNotNull);
      expect(stored!.year, _year);
      expect(stored.month, _month);
      expect(stored.sections.single.people.single.name, 'Kowalski Jan');
    });
  });
}
