import '../models/crew_roster.dart';

/// Szuka drużyny na płachcie, w której dana osoba (po numerze służbowym)
/// jest wpisana jako maszynista albo kursant na którejś z 3 zmian.
CrewTeam? findTeamForServiceNumber(CrewRoster roster, String serviceNumber) {
  for (final team in roster.teams) {
    final shifts = [team.shift1, team.shift2, team.shift3];
    final assigned = shifts.any(
      (s) =>
          s.machinistEvidenceNumber == serviceNumber ||
          s.traineeEvidenceNumber == serviceNumber,
    );
    if (assigned) return team;
  }
  return null;
}
