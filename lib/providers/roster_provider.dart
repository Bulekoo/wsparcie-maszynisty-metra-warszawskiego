import 'package:flutter/foundation.dart';

import '../data/repositories/roster_repository.dart';
import '../models/roster_entry.dart';

class RosterProvider extends ChangeNotifier {
  final _repository = RosterRepository();

  List<RosterEntry> rosters = [];
  bool isLoading = false;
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
    required Uint8List bytes,
    required String fileName,
    required String contentType,
    required String label,
    required String uploadedByUid,
  }) async {
    try {
      await _repository.addRoster(
        bytes: bytes,
        fileName: fileName,
        contentType: contentType,
        label: label,
        uploadedByUid: uploadedByUid,
      );
      await loadRosters();
      return true;
    } catch (e) {
      errorMessage = 'Nie udało się wgrać grafiku (tylko administrator może dodawać)';
      notifyListeners();
      return false;
    }
  }

  Future<bool> deleteRoster(RosterEntry entry) async {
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
