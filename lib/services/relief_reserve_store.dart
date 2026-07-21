import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/relief_break.dart';

/// Pula rezerwowych — lokalna, per-urządzenie (tak jak `localStorage`
/// w oryginalnym narzędziu): to ustawienie robocze dyspozytora/instruktora
/// na jego telefonie/komputerze, nie globalny stan synchronizowany.
class ReliefReserveStore {
  static String _key(int lineId) => 'relief_reserves_$lineId';

  Future<List<Reserve>> load(int lineId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key(lineId));
    if (raw == null) return [];
    final list = jsonDecode(raw) as List;
    return list.map((m) => Reserve.fromMap(Map<String, dynamic>.from(m as Map))).toList();
  }

  Future<void> save(int lineId, List<Reserve> reserves) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key(lineId), jsonEncode(reserves.map((r) => r.toMap()).toList()));
  }
}
