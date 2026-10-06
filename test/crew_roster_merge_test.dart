import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/crew_roster.dart';
import 'package:maszynista_metra/models/roster_strike.dart';
import 'package:maszynista_metra/models/train_number_change.dart';
import 'package:maszynista_metra/utils/crew_roster_merge.dart';

const _line = 'M1';
const _date = '2026-10-07';

ShiftAssignment _driver(String name, String number) =>
    ShiftAssignment(machinistName: name, machinistEvidenceNumber: number);

TrainNumberChangeLogEntry _log(String teamId, String oldTrain, String newTrain) => TrainNumberChangeLogEntry(
      teamId: teamId,
      oldTrain: oldTrain,
      newTrain: newTrain,
      reason: 'awaria',
      changedByUid: 'u1',
      changedByName: 'Jan Instruktor',
      changedAt: DateTime(2026, 10, 7, 6),
    );

/// Zatwierdzona płachta z historią zmian — dokładnie to, co poprzednie
/// zapisy (CrewRoster(...) od zera) po cichu kasowały.
CrewRoster _approvedRoster() => CrewRoster(
      line: _line,
      date: _date,
      teams: [
        CrewTeam(id: 'I', obiegAndTrain: '01082', shift1: _driver('Kowalski Jan', '1001')),
        CrewTeam(id: 'II', obiegAndTrain: '02084', shift2: _driver('Nowak Piotr', '1002')),
      ],
      approved: true,
      approvedByUid: 'u0',
      approvedByName: 'Anna Instruktor',
      approvedAt: DateTime(2026, 10, 6, 20),
      trainNumberChanges: [_log('I', '080', '082')],
    );

void main() {
  group('applyImportedCrewTeams (F035 — import nie kasuje skreśleń)', () {
    test('zmiana ze skreśleniem zostaje taka, jak na serwerze, reszta idzie ze zdjęcia', () {
      // Rano: Nowak skreślony (UW), w to miejsce wpisany Kowalski.
      final current = CrewRoster(
        line: _line,
        date: _date,
        teams: [
          CrewTeam(
            id: 'V',
            obiegAndTrain: '05082',
            shift1: _driver('Adamski Jan', '1001'),
            shift2: ShiftAssignment(
              machinistName: 'Kowalski Piotr',
              machinistEvidenceNumber: '1002',
              machinistStrike: const RosterStrike(name: 'Nowak Jan', evidenceNumber: '1003', code: 'UW'),
            ),
          ),
        ],
      );
      // Po południu zdjęcie tej samej papierowej płachty: model czyta
      // przekreślonego Nowaka jak zwykłe nazwisko, a zmianę I poprawnie.
      final result = applyImportedCrewTeams(
        current: current,
        line: _line,
        date: _date,
        imported: [
          CrewTeam(
            id: 'V',
            shift1: _driver('Adamski Jan', '1001'),
            shift2: _driver('Nowak Jan', '1003'),
          ),
        ],
      );

      final team = result.teams.single;
      expect(team.shift2.machinistName, 'Kowalski Piotr');
      expect(team.shift2.machinistStrike?.name, 'Nowak Jan');
      expect(team.shift2.machinistStrike?.code, 'UW');
      expect(team.shift1.machinistName, 'Adamski Jan');
    });
  });

  group('applyTeamEdit (F058 — edycja drużyny na AKTUALNEJ płachcie)', () {
    test('edycja zmiany I nie cofa zmiany II wpisanej przez kogoś innego w międzyczasie', () {
      // Dialog zmiany I był otwarty na migawce bez zmiany II; w tym czasie
      // drugi instruktor wpisał zmianę II tej samej drużyny.
      final current = CrewRoster(
        line: _line,
        date: _date,
        teams: [
          CrewTeam(id: 'V', obiegAndTrain: '05082', shift2: _driver('Nowak Piotr', '1002')),
          CrewTeam(id: 'X', obiegAndTrain: '10090', shift3: _driver('Lis Adam', '1009')),
        ],
      );

      final result = applyTeamEdit(
        current: current,
        line: _line,
        date: _date,
        teamId: 'V',
        edit: (team) => team.copyWith(shift1: _driver('Kowalski Jan', '1001')),
      );

      final teamV = result.teams.firstWhere((t) => t.id == 'V');
      expect(teamV.shift1.machinistName, 'Kowalski Jan');
      expect(teamV.shift2.machinistName, 'Nowak Piotr');
      expect(teamV.obiegAndTrain, '05082');
      // Cudza drużyna nietknięta.
      expect(result.teams.firstWhere((t) => t.id == 'X').shift3.machinistName, 'Lis Adam');
    });

    test('zmiana pociągu z powodem dopisuje wpis do AKTUALNEJ historii i zachowuje zatwierdzenie', () {
      final result = applyTeamEdit(
        current: _approvedRoster(),
        line: _line,
        date: _date,
        teamId: 'I',
        edit: (team) => team.copyWith(obiegAndTrain: '01084'),
        logEntry: _log('I', '082', '084'),
      );

      expect(result.approved, isTrue);
      expect(result.teams.firstWhere((t) => t.id == 'I').obiegAndTrain, '01084');
      expect(result.teams.firstWhere((t) => t.id == 'I').shift1.machinistName, 'Kowalski Jan');
      expect(result.trainNumberChanges.map((c) => c.newTrain), ['082', '084']);
    });

    test('drużynę, której jeszcze nie ma, dopisuje z edycją nałożoną na pustą', () {
      final result = applyTeamEdit(
        current: null,
        line: _line,
        date: _date,
        teamId: 'S-26',
        edit: (team) => team.copyWith(obiegAndTrain: '26120'),
      );
      expect(result.teams.map((t) => t.id), ['S-26']);
      expect(result.teams.single.obiegAndTrain, '26120');
      expect(result.approved, isFalse);
    });
  });

  group('applyImportedCrewTeams (F001 — import płachty ze zdjęcia)', () {
    test('zachowuje zatwierdzenie i historię zmian numerów pociągów', () {
      final result = applyImportedCrewTeams(
        current: _approvedRoster(),
        line: _line,
        date: _date,
        imported: [CrewTeam(id: 'I', shift1: _driver('Wiśniewski Adam', '1003'))],
      );

      final data = result.toFirestore();
      expect(data['approved'], isTrue);
      expect(result.approvedByUid, 'u0');
      expect(result.approvedByName, 'Anna Instruktor');
      expect(result.approvedAt, DateTime(2026, 10, 6, 20));
      expect(result.trainNumberChanges, hasLength(1));
      expect(result.trainNumberChanges.single.newTrain, '082');
    });

    test('w istniejącej drużynie podmienia obsadę zmian, ale zostawia obieg/pociąg', () {
      final result = applyImportedCrewTeams(
        current: _approvedRoster(),
        line: _line,
        date: _date,
        imported: [
          CrewTeam(id: 'I', obiegAndTrain: '99999', shift1: _driver('Wiśniewski Adam', '1003')),
        ],
      );

      final team = result.teams.firstWhere((t) => t.id == 'I');
      expect(team.obiegAndTrain, '01082');
      expect(team.shift1.machinistName, 'Wiśniewski Adam');
      // Druga drużyna nietknięta.
      expect(result.teams.firstWhere((t) => t.id == 'II').shift2.machinistName, 'Nowak Piotr');
    });

    test('nową drużynę dopisuje, a bez dokumentu tworzy świeżą niezatwierdzoną płachtę', () {
      final result = applyImportedCrewTeams(
        current: null,
        line: _line,
        date: _date,
        imported: [CrewTeam(id: 'S-26', shift1: _driver('Zieliński Marek', '1004'))],
      );

      expect(result.line, _line);
      expect(result.date, _date);
      expect(result.approved, isFalse);
      expect(result.teams.map((t) => t.id), ['S-26']);
      expect(result.trainNumberChanges, isEmpty);
    });
  });

  group('applyObiegEdits (F022 — szybka edycja obiegów na migawce)', () {
    test('nakłada tylko obieg/pociąg, zachowując obsadę wpisaną w międzyczasie', () {
      // Inny instruktor po otwarciu tabelki obsadził zmianę 3 w drużynie I i
      // zatwierdził płachtę; tabelka tego nie widziała.
      final current = _approvedRoster().copyWith(
        teams: [
          CrewTeam(
            id: 'I',
            obiegAndTrain: '01082',
            shift1: _driver('Kowalski Jan', '1001'),
            shift3: _driver('Lewandowski Tomasz', '1005'),
          ),
          CrewTeam(id: 'II', obiegAndTrain: '02084', shift2: _driver('Nowak Piotr', '1002')),
        ],
      );
      // Migawka z chwili otwarcia ekranu: bez obsady zmiany 3 w drużynie I.
      final edited = [
        const CrewTeam(id: 'I', obiegAndTrain: '01090'),
        const CrewTeam(id: 'II', obiegAndTrain: '02084'),
      ];

      final result = applyObiegEdits(
        current: current,
        line: _line,
        date: _date,
        edited: edited,
        newLogEntries: [_log('I', '082', '090')],
      );

      final teamI = result.teams.firstWhere((t) => t.id == 'I');
      expect(teamI.obiegAndTrain, '01090');
      expect(teamI.shift1.machinistName, 'Kowalski Jan');
      expect(teamI.shift3.machinistName, 'Lewandowski Tomasz');
      expect(result.approved, isTrue);
      expect(result.approvedByName, 'Anna Instruktor');
      // Historia: stary wpis z serwera + nowy, w tej kolejności.
      expect(result.trainNumberChanges.map((c) => c.newTrain), ['082', '090']);
    });

    test('bez nowych wpisów historia zostaje dokładnie taka, jak na serwerze', () {
      final result = applyObiegEdits(
        current: _approvedRoster(),
        line: _line,
        date: _date,
        edited: const [CrewTeam(id: 'II', obiegAndTrain: '02086')],
      );
      expect(result.trainNumberChanges, hasLength(1));
      expect(result.teams.firstWhere((t) => t.id == 'II').obiegAndTrain, '02086');
      expect(result.teams.firstWhere((t) => t.id == 'I').obiegAndTrain, '01082');
    });

    test('drużyny usuniętej w międzyczasie nie wskrzesza z pustej migawki, ale wpisaną dopisuje', () {
      final result = applyObiegEdits(
        current: _approvedRoster(),
        line: _line,
        date: _date,
        edited: const [
          CrewTeam(id: 'S-30'), // pusty wiersz z migawki — nie dopisujemy
          CrewTeam(id: 'S-31', obiegAndTrain: '31120'), // instruktor coś wpisał
        ],
      );
      expect(result.teams.map((t) => t.id), ['I', 'II', 'S-31']);
    });

    test('bez dokumentu na serwerze zapisuje wszystkie wiersze tabelki', () {
      final result = applyObiegEdits(
        current: null,
        line: _line,
        date: _date,
        edited: const [CrewTeam(id: 'I'), CrewTeam(id: 'II', obiegAndTrain: '02084')],
      );
      expect(result.teams.map((t) => t.id), ['I', 'II']);
      expect(result.approved, isFalse);
    });
  });
}
