import 'package:flutter/foundation.dart';

import '../data/repositories/checklist_repository.dart';
import '../models/checklist.dart';

class ChecklistProvider extends ChangeNotifier {
  final _repository = ChecklistRepository();
  final DateTime today = DateTime.now();

  List<Checklist> checklists = [];
  final Map<int, Set<int>> _completedByChecklist = {};
  bool isLoading = false;

  Future<void> loadChecklists() async {
    isLoading = true;
    notifyListeners();
    checklists = await _repository.getChecklists();
    for (final checklist in checklists) {
      _completedByChecklist[checklist.id!] =
          await _repository.getCompletedItemIds(checklist.id!, today);
    }
    isLoading = false;
    notifyListeners();
  }

  Set<int> completedItemIds(int checklistId) =>
      _completedByChecklist[checklistId] ?? {};

  Future<void> toggleItem(int checklistId, int itemId, bool checked) async {
    await _repository.setItemChecked(itemId, today, checked);
    final set = _completedByChecklist.putIfAbsent(checklistId, () => {});
    if (checked) {
      set.add(itemId);
    } else {
      set.remove(itemId);
    }
    notifyListeners();
  }
}
