import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/adaptive_motion_profile.dart';

/// Przechowuje nauczone profile progów auto-wykrywania per model taboru
/// (patrz [AdaptiveMotionProfile]) — lokalnie na tym telefonie, tak jak
/// reszta ustawień auto-wykrywania (patrz MotionSettingsService), nie przez
/// Firestore. Jeden model jeżdżony przez wielu maszynistów na wielu
/// telefonach uczy się osobno na każdym z nich, dopasowując się m.in. do
/// konkretnego montażu telefonu w danej kabinie.
class AdaptiveMotionProfileService {
  static const _key = 'adaptive_motion_profiles_v1';

  Future<Map<String, AdaptiveMotionProfile>> getAll() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map(
        (modelGroup, data) => MapEntry(
          modelGroup,
          AdaptiveMotionProfile.fromMap(Map<String, dynamic>.from(data as Map)),
        ),
      );
    } catch (_) {
      return {};
    }
  }

  Future<AdaptiveMotionProfile?> get(String modelGroup) async {
    final all = await getAll();
    return all[modelGroup];
  }

  Future<void> _saveAll(Map<String, AdaptiveMotionProfile> profiles) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(
      profiles.map((modelGroup, profile) => MapEntry(modelGroup, profile.toMap())),
    );
    await prefs.setString(_key, encoded);
  }

  /// Dokłada jedną próbkę do profilu danego modelu — wywoływane WYŁĄCZNIE
  /// przy ręcznym potwierdzeniu odjazdu, nigdy przy auto (patrz komentarz w
  /// AdaptiveMotionProfile).
  Future<void> recordSample(
    String modelGroup, {
    required double departurePeak,
    required double quietFloorPeak,
  }) async {
    final all = await getAll();
    final current = all[modelGroup] ?? const AdaptiveMotionProfile();
    all[modelGroup] = current.withSample(
      departurePeak: departurePeak,
      quietFloorPeak: quietFloorPeak,
    );
    await _saveAll(all);
  }

  Future<void> reset(String modelGroup) async {
    final all = await getAll();
    if (all.remove(modelGroup) != null) {
      await _saveAll(all);
    }
  }
}
