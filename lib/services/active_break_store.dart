import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Trwały (przetrwa restart appki, ale nie inne urządzenie — lokalny stan
/// jednego maszynisty w danej chwili, patrz plan) zapis aktywnej przerwy —
/// obieg/kurs/przystanek, na który zegar ma wskoczyć po powrocie na
/// zegar, oraz szacowany czas powrotu. Bez tego restart appki w trakcie
/// przerwy (bardzo prawdopodobny przy 30–90 min) cofnąłby
/// [_applyShiftContext] do nominalnego obiegu z płachty, gubiąc skok — patrz
/// PunctualityClockScreen._applyShiftContext.
///
/// Ten sam kształt co PendingAutoEventStore — jeden klucz, jeden aktywny
/// wpis naraz, zwalidowany po [shiftId] (nie po numerze obiegu — obieg mógł
/// się właśnie zmienić w wyniku samej przerwy).
class ActiveBreakStore {
  static const _key = 'active_break_v1';

  Future<ActiveBreak?> load(String shiftId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (decoded['shiftId'] != shiftId) return null;
      return ActiveBreak.fromMap(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<void> save(ActiveBreak activeBreak) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(activeBreak.toMap()));
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}

class ActiveBreak {
  final String shiftId;
  final int lineId;
  final String dayType;
  final String obiegNumber;
  final int? runId;
  final int stopSequence;
  final DateTime? eta;
  final bool involvedObiegHandoff;

  const ActiveBreak({
    required this.shiftId,
    required this.lineId,
    required this.dayType,
    required this.obiegNumber,
    required this.runId,
    required this.stopSequence,
    required this.eta,
    required this.involvedObiegHandoff,
  });

  Map<String, dynamic> toMap() => {
        'shiftId': shiftId,
        'lineId': lineId,
        'dayType': dayType,
        'obiegNumber': obiegNumber,
        'runId': runId,
        'stopSequence': stopSequence,
        'eta': eta?.toIso8601String(),
        'involvedObiegHandoff': involvedObiegHandoff,
      };

  factory ActiveBreak.fromMap(Map<String, dynamic> map) => ActiveBreak(
        shiftId: map['shiftId'] as String,
        lineId: map['lineId'] as int,
        dayType: map['dayType'] as String,
        obiegNumber: map['obiegNumber'] as String,
        runId: map['runId'] as int?,
        stopSequence: map['stopSequence'] as int,
        eta: map['eta'] != null ? DateTime.tryParse(map['eta'] as String) : null,
        involvedObiegHandoff: map['involvedObiegHandoff'] as bool? ?? false,
      );
}
