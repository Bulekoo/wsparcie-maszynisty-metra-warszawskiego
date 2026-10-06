import 'package:flutter/foundation.dart';

import '../data/repositories/roster_repository.dart';
import '../models/roster_entry.dart';

class RosterProvider extends ChangeNotifier {
  RosterProvider({RosterRepository? repository}) : _repository = repository ?? RosterRepository();

  final RosterRepository _repository;

  List<RosterEntry> rosters = [];
  bool isLoading = false;

  /// Komunikat ostatniej nieudanej operacji. Czyszczony na początku KAŻDEJ
  /// kolejnej operacji — wcześniej jeden nieudany upload/usunięcie zostawiał
  /// go na stałe (loadRosters nie jest wołane, gdy lista już jest), a ekran
  /// Grafiki pokazywał ten tekst zamiast listy aż do restartu aplikacji.
  String? errorMessage;

  Future<void> loadRosters() async {
    isLoading = true;
    errorMessage = null;
    notifyListeners();
    try {
      rosters = await _repository.getRosters();
    } catch (e) {
      errorMessage = 'Nie udało się pobrać listy grafików';
    }
    isLoading = false;
    notifyListeners();
  }

  Future<bool> addRoster({
    required String label,
    required String line,
    required List<PickedRosterFile> files,
    required String uploadedByUid,
  }) async {
    errorMessage = null;
    try {
      await _repository.addRoster(
        label: label,
        line: line,
        files: files,
        uploadedByUid: uploadedByUid,
      );
      await loadRosters();
      return true;
    } catch (e) {
      errorMessage = 'Nie udało się wgrać grafiku. Spróbuj ponownie.';
      notifyListeners();
      return false;
    }
  }

  Future<bool> deleteRoster(RosterEntry entry) async {
    errorMessage = null;
    try {
      await _repository.deleteRoster(entry);
      rosters.removeWhere((r) => r.id == entry.id);
      notifyListeners();
      return true;
    } catch (e) {
      errorMessage = 'Nie udało się usunąć grafiku';
      notifyListeners();
      return false;
    }
  }
}
