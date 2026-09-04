import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/terminus_change.dart';

/// Ten sam kształt co ActiveBreakStore — jeden klucz, jeden aktywny wpis
/// naraz, zwalidowany po shiftId.
class PendingTerminusChangeStore {
  static const _key = 'pending_terminus_change_v1';

  Future<PendingTerminusChange?> load(String shiftId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (decoded['shiftId'] != shiftId) return null;
      return PendingTerminusChange.fromMap(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<void> save(PendingTerminusChange change) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(change.toMap()));
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}
