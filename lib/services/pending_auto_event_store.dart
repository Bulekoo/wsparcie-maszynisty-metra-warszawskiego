import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Trwały (przetrwa restart appki, ale nie inne urządzenie) odpowiednik
/// sesyjnej mapy `_pendingAutoEventDocId` na ekranie zegara punktualności —
/// wiąże numer sekwencji przystanku z id dokumentu auto-wykrycia w Firestore,
/// dopóki nie zostanie ono ręcznie poprawione albo obieg/kurs się nie zmieni.
/// Trzyma dane tylko dla JEDNEGO aktualnego kursu naraz (ten sam zakres co
/// dotychczasowa sesyjna mapa) — [runKey] to naturalny klucz kursu (nie
/// lokalne id z SQLite, które nie przetrwa reseeda), żeby dane po restarcie
/// dało się dopasować z powrotem do właściwego kursu.
class PendingAutoEventStore {
  static const _key = 'pending_auto_event_docids_v1';

  Future<Map<int, String>> loadForRun(String runKey) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (decoded['runKey'] != runKey) return {};
      final entries = (decoded['entries'] as Map<String, dynamic>?) ?? {};
      return entries.map((k, v) => MapEntry(int.parse(k), v as String));
    } catch (_) {
      return {};
    }
  }

  Future<void> save(String runKey, Map<int, String> pending) async {
    final prefs = await SharedPreferences.getInstance();
    if (pending.isEmpty) {
      await prefs.remove(_key);
      return;
    }
    await prefs.setString(
      _key,
      jsonEncode({
        'runKey': runKey,
        'entries': pending.map((k, v) => MapEntry(k.toString(), v)),
      }),
    );
  }
}
