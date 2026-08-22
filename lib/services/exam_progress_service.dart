import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/exam_question_stat.dart';
import '../models/exam_session_history_entry.dart';
import '../models/exam_session_snapshot.dart';

/// Lokalny (na tym telefonie, nie w Firestore) postęp w nauce do egzaminu
/// okresowego — gwiazdki, statystyki trudności pytań, historia sesji i
/// sesja w trakcie do wznowienia. Cztery osobne klucze w jednym serwisie,
/// tak jak MotionSettingsService grupuje pokrewne ustawienia.
class ExamProgressService {
  static const _starredKey = 'exam_starred_question_ids_v1';
  static const _statsKey = 'exam_question_stats_v1';
  static const _historyKey = 'exam_session_history_v1';
  static const _pausedSessionKey = 'exam_paused_session_v1';
  static const _historyCap = 15;

  // ===== Gwiazdki =====

  Future<Set<String>> getStarredIds() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_starredKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      return (jsonDecode(raw) as List).cast<String>().toSet();
    } catch (_) {
      return {};
    }
  }

  Future<Set<String>> toggleStarred(String questionId) async {
    final ids = await getStarredIds();
    if (!ids.remove(questionId)) ids.add(questionId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_starredKey, jsonEncode(ids.toList()));
    return ids;
  }

  // ===== Statystyki trudności pytań =====

  Future<Map<String, ExamQuestionStat>> getAllStats() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_statsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map(
        (id, data) => MapEntry(id, ExamQuestionStat.fromMap(Map<String, dynamic>.from(data as Map))),
      );
    } catch (_) {
      return {};
    }
  }

  Future<ExamQuestionStat> getStat(String questionId) async {
    final all = await getAllStats();
    return all[questionId] ?? const ExamQuestionStat();
  }

  Future<void> recordAnswer(String questionId, bool correct) async {
    final all = await getAllStats();
    final current = all[questionId] ?? const ExamQuestionStat();
    all[questionId] = current.withResult(correct);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _statsKey,
      jsonEncode(all.map((id, stat) => MapEntry(id, stat.toMap()))),
    );
  }

  // ===== Historia sesji (ostatnie 15, najnowsza pierwsza) =====

  Future<List<ExamSessionHistoryEntry>> getHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_historyKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List)
          .map((e) => ExamSessionHistoryEntry.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> appendHistory(ExamSessionHistoryEntry entry) async {
    final history = await getHistory();
    history.insert(0, entry);
    final trimmed = history.take(_historyCap).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_historyKey, jsonEncode(trimmed.map((e) => e.toMap()).toList()));
  }

  // ===== Sesja w trakcie (do wznowienia) =====

  Future<ExamSessionSnapshot?> getPausedSession() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_pausedSessionKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return ExamSessionSnapshot.fromMap(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> savePausedSession(ExamSessionSnapshot snapshot) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pausedSessionKey, jsonEncode(snapshot.toMap()));
  }

  Future<void> clearPausedSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_pausedSessionKey);
  }
}
