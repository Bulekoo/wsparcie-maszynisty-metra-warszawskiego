import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/incident.dart';
import 'package:maszynista_metra/screens/train_logbook_screen.dart';

Incident _fault(String description, {String? firestoreId, int hour = 8}) => Incident(
      timestamp: DateTime(2026, 10, 7, hour),
      category: IncidentCategory.technical,
      severity: IncidentSeverity.medium,
      location: 'Skład 12',
      description: description,
      isRollingStockFault: true,
      trainNumber: '12',
      firestoreId: firestoreId,
    );

Incident _resolution({String? resolves, int hour = 9}) => Incident(
      timestamp: DateTime(2026, 10, 7, hour),
      category: IncidentCategory.technical,
      severity: IncidentSeverity.medium,
      location: 'Skład 12',
      description: 'Usterka usunięta',
      isRollingStockFault: true,
      trainNumber: '12',
      isResolution: true,
      resolvesIncidentId: resolves,
    );

void main() {
  test('F005: wpis "usunięto" bez id NIE zamyka niezsynchronizowanych usterek (null == null)', () {
    final threads = buildFaultThreads([
      _fault('drzwi', firestoreId: null),
      _fault('hamulec', firestoreId: null, hour: 7),
      _resolution(resolves: null),
    ]);
    expect(threads, hasLength(2));
    expect(threads.every((t) => t.isOpen), isTrue,
        reason: 'jedno "usunięto" bez powiązania nie może oznaczać wszystkich usterek jako rozwiązanych');
  });

  test('usunięcie dopasowuje się po firestoreId usterki, inne usterki zostają otwarte', () {
    final threads = buildFaultThreads([
      _fault('drzwi', firestoreId: 'f1', hour: 7),
      _fault('hamulec', firestoreId: 'f2', hour: 8),
      _resolution(resolves: 'f1'),
    ]);
    // Najnowsza usterka pierwsza.
    expect(threads.map((t) => t.fault.description), equals(['hamulec', 'drzwi']));
    expect(threads[0].isOpen, isTrue);
    expect(threads[1].isOpen, isFalse);
    expect(threads[1].resolutions.single.resolvesIncidentId, 'f1');
  });

  test('copyWithSyncState dokleja id bez ruszania treści zgłoszenia', () {
    final fault = _fault('drzwi');
    final synced = fault.copyWithSyncState(id: 7, firestoreId: 'f9', synced: true);
    expect(synced.id, 7);
    expect(synced.firestoreId, 'f9');
    expect(synced.synced, isTrue);
    expect(synced.description, fault.description);
    expect(synced.trainNumber, fault.trainNumber);
    expect(synced.isRollingStockFault, isTrue);
    // Po doklejeniu id usterka da się zamknąć wpisem "usunięto".
    expect(buildFaultThreads([synced, _resolution(resolves: 'f9')]).single.isOpen, isFalse);
  });
}
