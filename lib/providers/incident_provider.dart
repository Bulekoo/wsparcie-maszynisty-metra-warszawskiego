import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/repositories/incident_repository.dart';
import '../models/incident.dart';
import '../services/incident_sync_service.dart';

class IncidentProvider extends ChangeNotifier {
  final _repository = IncidentRepository();
  final _syncService = IncidentSyncService();

  List<Incident> incidents = [];
  bool isLoading = false;

  Future<void> loadIncidents() async {
    isLoading = true;
    notifyListeners();
    incidents = await _repository.getIncidents();
    isLoading = false;
    notifyListeners();
    // Best-effort: dogania synchronizację zgłoszeń zapisanych offline.
    unawaited(_syncPending(null, null));
  }

  Future<void> addIncident(Incident incident, {String? reporterId, String? reporterName}) async {
    final id = await _repository.addIncident(incident);
    await loadIncidents();
    unawaited(_pushOne(id, incident, reporterId, reporterName));
  }

  Future<void> _pushOne(int id, Incident incident, String? reporterId, String? reporterName) async {
    if (reporterId == null || reporterName == null) return;
    try {
      final firestoreId = await _syncService.push(incident, reporterId: reporterId, reporterName: reporterName);
      await _repository.markSynced(id);
      await _repository.setFirestoreId(id, firestoreId);
      final index = incidents.indexWhere((i) => i.id == id);
      if (index != -1) {
        incidents = await _repository.getIncidents();
        notifyListeners();
      }
    } catch (_) {
      // Brak zasięgu lub inny błąd — spróbujemy ponownie przy następnym loadIncidents().
    }
  }

  Future<void> _syncPending(String? reporterId, String? reporterName) async {
    if (reporterId == null || reporterName == null) return;
    final pending = await _repository.getUnsyncedIncidents();
    for (final incident in pending) {
      await _pushOne(incident.id!, incident, reporterId, reporterName);
    }
  }

  /// Woła to ekran po zalogowaniu, żeby dogonić synchronizację zgłoszeń
  /// zapisanych, zanim znaliśmy tożsamość zgłaszającego lub offline.
  Future<void> syncPendingFor(String reporterId, String reporterName) =>
      _syncPending(reporterId, reporterName);

  /// Edytuje własne (lokalne) zgłoszenie — patrz [Incident.copyWithEdits].
  /// Best-effort dogania współdzieloną kopię w Firestore, jeśli już się
  /// zsynchronizowała (ma [Incident.firestoreId]); jeśli nie zdążyła jeszcze
  /// wypchnąć się choć raz, edycja i tak trafi tam poprawnie przy tym
  /// pierwszym wypchnięciu.
  Future<void> updateIncident(Incident edited) async {
    await _repository.updateIncident(edited);
    incidents = await _repository.getIncidents();
    notifyListeners();
    final firestoreId = edited.firestoreId;
    if (firestoreId == null) return;
    try {
      await _syncService.update(
        firestoreId,
        severity: edited.severity,
        description: edited.description,
      );
    } catch (_) {
      // Brak zasięgu — współdzielona kopia zostanie nieaktualna do następnej
      // ręcznej edycji; nie ma tu kolejki doganiającej jak przy addIncident.
    }
  }

  Future<void> deleteIncident(Incident incident) async {
    if (incident.id != null) await _repository.deleteIncident(incident.id!);
    incidents = await _repository.getIncidents();
    notifyListeners();
    final firestoreId = incident.firestoreId;
    if (firestoreId == null) return;
    try {
      await _syncService.delete(firestoreId);
    } catch (_) {
      // Brak zasięgu — współdzielona kopia zostanie osierocona; instruktor
      // może ją i tak usunąć ręcznie z panelu zgłoszeń.
    }
  }
}
