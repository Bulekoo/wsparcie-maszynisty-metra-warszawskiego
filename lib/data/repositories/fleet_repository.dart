import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../../models/fleet_train.dart';

/// Zestawienie taboru (składy i ich wagony) wczytywane z assets/fleet.json —
/// dane statyczne, więc trzymane w pamięci po pierwszym wczytaniu zamiast
/// zasiewać nimi lokalną bazę jak rozkład jazdy.
class FleetRepository {
  static List<FleetModelGroup>? _modelGroups;
  static List<FleetTrain>? _trains;

  Future<List<FleetModelGroup>> getModelGroups() async {
    await _ensureLoaded();
    return _modelGroups!;
  }

  Future<List<FleetTrain>> getTrainsForGroup(String modelGroupId) async {
    await _ensureLoaded();
    return _trains!.where((t) => t.modelGroup == modelGroupId).toList();
  }

  /// Wszystkie składy z całego zestawienia, posortowane po numerze — do
  /// przeglądu "książek pokładowych" wszystkich składów naraz.
  Future<List<FleetTrain>> getAllTrains() async {
    await _ensureLoaded();
    final trains = List<FleetTrain>.from(_trains!);
    trains.sort((a, b) => a.number.compareTo(b.number));
    return trains;
  }

  Future<FleetTrain?> getTrain(String modelGroupId, String number) async {
    await _ensureLoaded();
    for (final train in _trains!) {
      if (train.modelGroup == modelGroupId && train.number == number) {
        return train;
      }
    }
    return null;
  }

  /// Szuka składu po samym numerze, niezależnie od serii — używane do
  /// podpowiedzenia typu/serii na podstawie numeru pociągu z aktywnej
  /// służby (patrz ShiftProvider.currentTrainNumber), gdzie seria nie jest
  /// jeszcze znana.
  Future<FleetTrain?> findTrainByNumber(String number) async {
    await _ensureLoaded();
    for (final train in _trains!) {
      if (train.number == number) return train;
    }
    return null;
  }

  static Future<void> _ensureLoaded() async {
    if (_modelGroups != null) return;
    final raw = await rootBundle.loadString('assets/fleet.json');
    final data = json.decode(raw) as Map<String, dynamic>;
    _modelGroups = (data['modelGroups'] as List)
        .map((m) => FleetModelGroup.fromMap(m as Map<String, dynamic>))
        .toList();
    _trains = (data['trains'] as List)
        .map((t) => FleetTrain.fromMap(t as Map<String, dynamic>))
        .toList();
  }
}
