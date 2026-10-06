import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/incident.dart';
import 'package:maszynista_metra/providers/incident_provider.dart';

Incident _incident({int? id, bool synced = false, String? firestoreId}) => Incident(
      id: id,
      timestamp: DateTime(2026, 10, 7, 8, 30),
      category: IncidentCategory.technical,
      severity: IncidentSeverity.medium,
      location: 'M1 · Stacja: Kabaty',
      description: 'Usterka drzwi',
      synced: synced,
      firestoreId: firestoreId,
    );

void main() {
  test('F009: zgłoszenie zapisane offline (synced=0, bez firestoreId) jest do wypchnięcia', () {
    final plan = planPendingSync([_incident(id: 1)], inFlight: {});
    expect(plan.toPush.map((i) => i.id), equals([1]));
    expect(plan.toMarkSynced, isEmpty);
  });

  test('zgłoszenie z firestoreId, ale synced=0, dostaje tylko flagę — bez drugiego push (brak duplikatu)', () {
    // Push się powiódł, appka padła zanim zapisała synced=1.
    final plan = planPendingSync([_incident(id: 2, firestoreId: 'abc')], inFlight: {});
    expect(plan.toPush, isEmpty);
    expect(plan.toMarkSynced.map((i) => i.id), equals([2]));
  });

  test('zgłoszenie, którego push właśnie trwa, jest pomijane (addIncident równolegle z dogonieniem)', () {
    final plan = planPendingSync([_incident(id: 3), _incident(id: 4)], inFlight: {3});
    expect(plan.toPush.map((i) => i.id), equals([4]));
  });

  test('zgłoszenia już zsynchronizowane albo bez lokalnego id nie są ponawiane', () {
    final plan = planPendingSync(
      [_incident(id: 5, synced: true, firestoreId: 'x'), _incident(id: null)],
      inFlight: {},
    );
    expect(plan.toPush, isEmpty);
    expect(plan.toMarkSynced, isEmpty);
  });
}
