import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/repositories/checklist_repository.dart';
import '../models/checklist.dart';

/// Śledzi odhaczone pozycje checklist w odniesieniu do trwającej służby, a
/// nie do dnia kalendarzowego: zaznaczenia mają zostać widoczne przez cały
/// czas trwania służby (także po odświeżeniu strony) i zresetować się
/// dopiero po jej zakończeniu (patrz resetForNewShiftCycle, wołane z
/// HomeScreen po udanym zakończeniu służby).
class ChecklistProvider extends ChangeNotifier {
  static const _boundaryKey = 'checklist_cycle_boundary';

  final _repository = ChecklistRepository();
  DateTime _cycleBoundary = DateTime.fromMillisecondsSinceEpoch(0);

  List<Checklist> checklists = [];
  final Map<int, Set<int>> _completedByChecklist = {};
  bool isLoading = false;

  Future<void> loadChecklists() async {
    isLoading = true;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    final storedBoundary = prefs.getString(_boundaryKey);
    if (storedBoundary != null) {
      _cycleBoundary = DateTime.parse(storedBoundary);
    }
    checklists = await _repository.getChecklists();
    for (final checklist in checklists) {
      _completedByChecklist[checklist.id!] =
          await _repository.getCompletedItemIds(checklist.id!, _cycleBoundary);
    }
    isLoading = false;
    notifyListeners();
  }

  Set<int> completedItemIds(int checklistId) =>
      _completedByChecklist[checklistId] ?? {};

  Future<void> toggleItem(int checklistId, int itemId, bool checked) async {
    await _repository.setItemChecked(itemId, checked);
    final set = _completedByChecklist.putIfAbsent(checklistId, () => {});
    if (checked) {
      set.add(itemId);
    } else {
      set.remove(itemId);
    }
    notifyListeners();
  }

  /// Wywoływane po zakończeniu służby: przesuwa granicę cyklu na teraz, więc
  /// wszystkie dotychczasowe zaznaczenia (sprzed tego momentu) przestają się
  /// liczyć jako aktualne — checklisty wracają do stanu niezaznaczonego,
  /// gotowe na kolejną służbę.
  Future<void> resetForNewShiftCycle() async {
    _cycleBoundary = DateTime.now();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_boundaryKey, _cycleBoundary.toIso8601String());
    for (final set in _completedByChecklist.values) {
      set.clear();
    }
    notifyListeners();
  }
}
