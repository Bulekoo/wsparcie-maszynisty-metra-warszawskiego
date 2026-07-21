import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/relief_break.dart';

/// Wszystkie ustawienia/korekty poza pulą rezerwowych (osobno w
/// [ReliefReserveStore]) — odpowiednik reszty kluczy `localStorage` (`pm_*`)
/// z oryginalnego narzędzia. Lokalne, per-urządzenie, per-linia.
class ReliefSettings {
  final Map<String, List<BreakAssignment>> manual;
  final Map<String, String> trainNumbers;
  final Map<String, BreakKind> forceKind;
  final Map<String, bool> throughShiftBy;
  final int earliestStart;
  final Map<BreakStation, int> earliestByStation;
  final Map<String, int> earliestByObieg;
  final Map<String, int> entry2ndByObieg;
  final int xferBufferMin;
  final bool peaksNotFirst;
  final List<String> order;
  final int globalDelayMin;
  final int columns;
  final double fontScale;

  const ReliefSettings({
    this.manual = const {},
    this.trainNumbers = const {},
    this.forceKind = const {},
    this.throughShiftBy = const {},
    this.earliestStart = 14 * 3600 + 30 * 60,
    this.earliestByStation = const {},
    this.earliestByObieg = const {},
    this.entry2ndByObieg = const {},
    this.xferBufferMin = kXferBufferMin,
    this.peaksNotFirst = false,
    this.order = const [],
    this.globalDelayMin = 0,
    this.columns = 4,
    this.fontScale = 1,
  });

  ReliefSettings copyWith({
    Map<String, List<BreakAssignment>>? manual,
    Map<String, String>? trainNumbers,
    Map<String, BreakKind>? forceKind,
    Map<String, bool>? throughShiftBy,
    int? earliestStart,
    Map<BreakStation, int>? earliestByStation,
    Map<String, int>? earliestByObieg,
    Map<String, int>? entry2ndByObieg,
    int? xferBufferMin,
    bool? peaksNotFirst,
    List<String>? order,
    int? globalDelayMin,
    int? columns,
    double? fontScale,
  }) =>
      ReliefSettings(
        manual: manual ?? this.manual,
        trainNumbers: trainNumbers ?? this.trainNumbers,
        forceKind: forceKind ?? this.forceKind,
        throughShiftBy: throughShiftBy ?? this.throughShiftBy,
        earliestStart: earliestStart ?? this.earliestStart,
        earliestByStation: earliestByStation ?? this.earliestByStation,
        earliestByObieg: earliestByObieg ?? this.earliestByObieg,
        entry2ndByObieg: entry2ndByObieg ?? this.entry2ndByObieg,
        xferBufferMin: xferBufferMin ?? this.xferBufferMin,
        peaksNotFirst: peaksNotFirst ?? this.peaksNotFirst,
        order: order ?? this.order,
        globalDelayMin: globalDelayMin ?? this.globalDelayMin,
        columns: columns ?? this.columns,
        fontScale: fontScale ?? this.fontScale,
      );

  Map<String, dynamic> toMap() => {
        'manual': manual.map((k, v) => MapEntry(k, v.map((a) => a.toMap()).toList())),
        'trainNumbers': trainNumbers,
        'forceKind': forceKind.map((k, v) => MapEntry(k, v.name)),
        'throughShiftBy': throughShiftBy,
        'earliestStart': earliestStart,
        'earliestByStation': earliestByStation.map((k, v) => MapEntry(k.code, v)),
        'earliestByObieg': earliestByObieg,
        'entry2ndByObieg': entry2ndByObieg,
        'xferBufferMin': xferBufferMin,
        'peaksNotFirst': peaksNotFirst,
        'order': order,
        'globalDelayMin': globalDelayMin,
        'columns': columns,
        'fontScale': fontScale,
      };

  factory ReliefSettings.fromMap(Map<String, dynamic> map) {
    final manualRaw = (map['manual'] as Map?) ?? {};
    final manual = <String, List<BreakAssignment>>{};
    for (final entry in manualRaw.entries) {
      final list = (entry.value as List?)
              ?.map((m) => BreakAssignment.fromMap(Map<String, dynamic>.from(m as Map)))
              .whereType<BreakAssignment>()
              .toList() ??
          const [];
      manual[entry.key as String] = list;
    }
    final forceKindRaw = (map['forceKind'] as Map?) ?? {};
    final forceKind = <String, BreakKind>{};
    for (final entry in forceKindRaw.entries) {
      final k = BreakKind.values.where((k) => k.name == entry.value).firstOrNull;
      if (k != null) forceKind[entry.key as String] = k;
    }
    final earliestByStationRaw = (map['earliestByStation'] as Map?) ?? {};
    final earliestByStation = <BreakStation, int>{};
    for (final entry in earliestByStationRaw.entries) {
      final s = BreakStationCode.fromCode(entry.key as String);
      if (s != null) earliestByStation[s] = entry.value as int;
    }
    return ReliefSettings(
      manual: manual,
      trainNumbers: Map<String, String>.from((map['trainNumbers'] as Map?) ?? {}),
      forceKind: forceKind,
      throughShiftBy: Map<String, bool>.from((map['throughShiftBy'] as Map?) ?? {}),
      earliestStart: map['earliestStart'] as int? ?? (14 * 3600 + 30 * 60),
      earliestByStation: earliestByStation,
      earliestByObieg: Map<String, int>.from((map['earliestByObieg'] as Map?) ?? {}),
      entry2ndByObieg: Map<String, int>.from((map['entry2ndByObieg'] as Map?) ?? {}),
      xferBufferMin: map['xferBufferMin'] as int? ?? kXferBufferMin,
      peaksNotFirst: map['peaksNotFirst'] as bool? ?? false,
      order: (map['order'] as List?)?.cast<String>() ?? const [],
      globalDelayMin: map['globalDelayMin'] as int? ?? 0,
      columns: map['columns'] as int? ?? 4,
      fontScale: (map['fontScale'] as num?)?.toDouble() ?? 1,
    );
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

class ReliefSettingsStore {
  static String _key(int lineId) => 'relief_settings_$lineId';

  Future<ReliefSettings> load(int lineId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key(lineId));
    if (raw == null) return const ReliefSettings();
    try {
      return ReliefSettings.fromMap(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } catch (_) {
      return const ReliefSettings();
    }
  }

  Future<void> save(int lineId, ReliefSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key(lineId), jsonEncode(settings.toMap()));
  }
}
