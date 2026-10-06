import 'monthly_schedule.dart';

/// Jedna, atomowa zmiana grafiku miesięcznego (komórka, osoba, sekcja,
/// legenda). Ekran nie zapisuje już całego dokumentu zbudowanego z lokalnej
/// kopii — bo przy równoległej edycji przez dwóch instruktorów (albo po
/// edycji offline) cały cudzy wkład z międzyczasu ginął przy pierwszym
/// set(). Zamiast tego każda edycja jest opisana jako [MonthlyScheduleEdit]
/// i nakładana w transakcji Firestore na AKTUALNY dokument (patrz
/// MonthlyScheduleSyncService.applyEdit). [apply] jest czystą funkcją, żeby
/// dało się ją testować bez Firestore.
sealed class MonthlyScheduleEdit {
  const MonthlyScheduleEdit();

  MonthlySchedule apply(MonthlySchedule current);
}

/// Zmiana jednej komórki (jedna osoba, jeden dzień). Jeśli osoby/sekcji już
/// nie ma w aktualnym dokumencie (ktoś ją w międzyczasie usunął), nic nie
/// wskrzeszamy — zmiana jest pomijana.
class GrafikCellEdit extends MonthlyScheduleEdit {
  final String sectionId;
  final String personId;
  final int day;
  final GrafikCell cell;

  const GrafikCellEdit({
    required this.sectionId,
    required this.personId,
    required this.day,
    required this.cell,
  });

  @override
  MonthlySchedule apply(MonthlySchedule current) => current.copyWithSections([
        for (final s in current.sections)
          s.id != sectionId
              ? s
              : s.copyWithPeople([
                  for (final p in s.people) p.id == personId ? p.copyWithCell(day, cell) : p,
                ]),
      ]);
}

/// Dodanie (albo podmiana po id) osoby w sekcji. Sekcje drużyn istnieją w
/// widoku zawsze, ale w dokumencie dopiero po pierwszym wpisie — dlatego
/// nosimy [section] jako szablon (id, etykieta, czy rezerwa), żeby móc ją
/// założyć, gdy jej jeszcze nie ma; istniejącej sekcji nie ruszamy poza
/// listą osób.
class GrafikPersonUpsert extends MonthlyScheduleEdit {
  final GrafikSection section;
  final GrafikPerson person;

  const GrafikPersonUpsert({required this.section, required this.person});

  @override
  MonthlySchedule apply(MonthlySchedule current) {
    final index = current.sections.indexWhere((s) => s.id == section.id);
    if (index == -1) {
      return current.copyWithSections([
        ...current.sections,
        GrafikSection(id: section.id, label: section.label, isReserve: section.isReserve, people: [person]),
      ]);
    }
    final existing = current.sections[index];
    final people = List<GrafikPerson>.from(existing.people);
    final personIndex = people.indexWhere((p) => p.id == person.id);
    if (personIndex == -1) {
      people.add(person);
    } else {
      people[personIndex] = person;
    }
    final sections = List<GrafikSection>.from(current.sections);
    sections[index] = existing.copyWithPeople(people);
    return current.copyWithSections(sections);
  }
}

class GrafikPersonRemoval extends MonthlyScheduleEdit {
  final String sectionId;
  final String personId;

  const GrafikPersonRemoval({required this.sectionId, required this.personId});

  @override
  MonthlySchedule apply(MonthlySchedule current) => current.copyWithSections([
        for (final s in current.sections)
          s.id != sectionId ? s : s.copyWithPeople(s.people.where((p) => p.id != personId).toList()),
      ]);
}

/// Dodanie nowej sekcji (grupy rezerwowej). Gdy sekcja o tym id już jest
/// (ktoś dodał tę samą grupę równolegle), zostaje ta z serwera razem z
/// osobami — nie nadpisujemy jej pustą.
class GrafikSectionAdd extends MonthlyScheduleEdit {
  final GrafikSection section;

  const GrafikSectionAdd(this.section);

  @override
  MonthlySchedule apply(MonthlySchedule current) {
    if (current.sections.any((s) => s.id == section.id)) return current;
    return current.copyWithSections([...current.sections, section]);
  }
}

class GrafikSectionRemoval extends MonthlyScheduleEdit {
  final String sectionId;

  const GrafikSectionRemoval(this.sectionId);

  @override
  MonthlySchedule apply(MonthlySchedule current) =>
      current.copyWithSections(current.sections.where((s) => s.id != sectionId).toList());
}

/// Podmiana legendy godzin — dialog edytuje ją w całości, więc to jedno
/// pole jest zastępowane, ale sekcje zostają takie, jakie są na serwerze.
class GrafikLegendEdit extends MonthlyScheduleEdit {
  final Map<String, String> hourLegend;

  const GrafikLegendEdit(this.hourLegend);

  @override
  MonthlySchedule apply(MonthlySchedule current) => current.copyWithLegend(hourLegend);
}
