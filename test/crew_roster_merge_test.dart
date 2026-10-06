import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/crew_roster.dart';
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
