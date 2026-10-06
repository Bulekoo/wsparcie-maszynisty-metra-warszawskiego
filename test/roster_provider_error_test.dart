import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/data/repositories/roster_repository.dart';
import 'package:maszynista_metra/models/roster_entry.dart';
import 'package:maszynista_metra/providers/roster_provider.dart';

RosterEntry _entry(String id) => RosterEntry(
      id: id,
      label: 'Grafik $id',
      line: 'M1',
      pages: const [],
      uploadedAt: DateTime(2026, 10, 1),
      uploadedByUid: 'admin',
    );

/// Repozytorium bez Firebase: lista stała, usuwanie pada tylko dla
/// wskazanych id (symulacja braku zasięgu przy jednym kliknięciu).
class _FakeRosterRepository extends RosterRepository {
  _FakeRosterRepository(this.entries, {this.failDeleteFor = const {}});

  final List<RosterEntry> entries;
  final Set<String> failDeleteFor;

  @override
  Future<List<RosterEntry>> getRosters() async => List.of(entries);

  @override
  Future<void> deleteRoster(RosterEntry entry) async {
    if (failDeleteFor.contains(entry.id)) throw Exception('brak sieci');
    entries.removeWhere((e) => e.id == entry.id);
  }
}

void main() {
  test('F036: nieudane usunięcie nie chowa listy, a kolejna udana operacja czyści błąd', () async {
    final entries = [for (var i = 1; i <= 5; i++) _entry('$i')];
    final provider = RosterProvider(
      repository: _FakeRosterRepository(entries, failDeleteFor: {'3'}),
    );
    await provider.loadRosters();
    expect(provider.rosters, hasLength(5));

    expect(await provider.deleteRoster(_entry('3')), isFalse);
    expect(provider.errorMessage, isNotNull);
    // Pozostałe grafiki są nadal poprawne — nie wolno ich "zgubić" za
    // komunikatem błędu.
    expect(provider.rosters, hasLength(5));

    expect(await provider.deleteRoster(_entry('1')), isTrue);
    expect(provider.rosters.map((r) => r.id), ['2', '3', '4', '5']);
    expect(provider.errorMessage, isNull, reason: 'stary błąd nie może być lepki');
  });

  test('błąd z poprzedniego usunięcia nie przeżywa kolejnej próby, nawet nieudanej', () async {
    final provider = RosterProvider(
      repository: _FakeRosterRepository([_entry('1')], failDeleteFor: {'1'}),
    );
    await provider.loadRosters();
    await provider.deleteRoster(_entry('1'));
    final first = provider.errorMessage;
    await provider.deleteRoster(_entry('1'));
    expect(provider.errorMessage, first);
    expect(provider.rosters, hasLength(1));
  });
}
