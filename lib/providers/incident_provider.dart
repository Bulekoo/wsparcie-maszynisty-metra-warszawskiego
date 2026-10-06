import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/repositories/incident_repository.dart';
import '../models/incident.dart';
import '../services/incident_sync_service.dart';

/// Co zrobić z lokalnymi zgłoszeniami oznaczonymi `synced = 0` przy
/// kolejnej próbie dogonienia synchronizacji — czysta logika, żeby dało się
/// ją przetestować bez SQLite i Firestore.
///
/// Idempotencja: zgłoszenie, które ma już [Incident.firestoreId], zostało
/// wypchnięte (push się powiódł, tylko lokalna flaga `synced` nie zdążyła
/// się zapisać) — wypchnięcie go drugi raz stworzyłoby DUPLIKAT dokumentu u
/// instruktora. Takie trafia do [toMarkSynced], nie do [toPush].
class PendingSyncPlan {
  final List<Incident> toPush;
  final List<Incident> toMarkSynced;

  const PendingSyncPlan({required this.toPush, required this.toMarkSynced});

  static const empty = PendingSyncPlan(toPush: [], toMarkSynced: []);
}

PendingSyncPlan planPendingSync(
  List<Incident> unsynced, {
  required Set<int> inFlight,
}) {
  final toPush = <Incident>[];
  final toMarkSynced = <Incident>[];
  for (final incident in unsynced) {
    final id = incident.id;
    // Bez lokalnego id nie da się potem oznaczyć wiersza jako zsynchronizowanego
    // — wypchnięcie "w ciemno" zostawiłoby go do ponawiania w nieskończoność.
    if (id == null) continue;
    if (incident.synced) continue;
    // Już w trakcie wypychania (np. addIncident wypycha od razu, a równolegle
    // loadIncidents uruchomił dogonienie) — drugi push zrobiłby duplikat.
    if (inFlight.contains(id)) continue;
    if (incident.firestoreId != null) {
      toMarkSynced.add(incident);
    } else {
      toPush.add(incident);
    }
  }
  return PendingSyncPlan(toPush: toPush, toMarkSynced: toMarkSynced);
}

class IncidentProvider extends ChangeNotifier {
  final _repository = IncidentRepository();
  final _syncService = IncidentSyncService();

  List<Incident> incidents = [];
  bool isLoading = false;

  /// Tożsamość zgłaszającego, znana od zalogowania (patrz [syncPendingFor]
  /// wołane z HomeScreen). Bez niej nie da się wypchnąć zgłoszenia do
  /// współdzielonej bazy (dokument musi mieć reporterId/reporterName), więc
  /// zgłoszenia zapisane offline czekają tu na nią.
  String? _reporterId;
  String? _reporterName;

  /// Lokalne id zgłoszeń, których push właśnie trwa — chroni przed podwójnym
  /// wypchnięciem tego samego wiersza przez dwa równoległe wywołania
  /// (addIncident + dogonienie z loadIncidents/retryPending).
  final Set<int> _inFlight = {};
  bool _syncRunning = false;

  Future<void> loadIncidents() async {
    isLoading = true;
    notifyListeners();
    try {
      incidents = await _repository.getIncidents();
    } catch (_) {
      // Np. brak SQLite w testach widgetowych — lista zostaje pusta, a
      // ekran nie wywraca się na nieobsłużonym wyjątku z unawaited.
    }
    isLoading = false;
    notifyListeners();
    // Best-effort: dogania synchronizację zgłoszeń zapisanych offline.
    unawaited(retryPending());
  }

  Future<void> addIncident(Incident incident, {String? reporterId, String? reporterName}) async {
    if (reporterId != null && reporterName != null) {
      _reporterId = reporterId;
      _reporterName = reporterName;
    }
    final id = await _repository.addIncident(incident);
    // Rezerwujemy id PRZED loadIncidents — ono samo uruchamia dogonienie
    // (retryPending), które inaczej wypchnęłoby ten świeży wiersz równolegle
    // z _pushOne poniżej, dając duplikat dokumentu w Firestore.
    _inFlight.add(id);
    await loadIncidents();
    unawaited(_pushOne(id, incident));
  }

  /// Wypycha jedno zgłoszenie. Kolejność zapisu lokalnego ma znaczenie:
  /// najpierw firestoreId, potem flaga synced — jeśli appka padnie między
  /// nimi, [planPendingSync] rozpozna wiersz po firestoreId i tylko dopnie
  /// flagę, zamiast wypychać go drugi raz.
  Future<void> _pushOne(int id, Incident incident) async {
    final reporterId = _reporterId;
    final reporterName = _reporterName;
    if (reporterId == null || reporterName == null) {
      _inFlight.remove(id);
      return;
    }
    _inFlight.add(id);
    try {
      final firestoreId = await _syncService.push(incident, reporterId: reporterId, reporterName: reporterName);
      await _repository.setFirestoreId(id, firestoreId);
      await _repository.markSynced(id);
      incidents = await _repository.getIncidents();
      notifyListeners();
    } catch (_) {
      // Brak zasięgu lub inny błąd — spróbujemy ponownie przy następnym retryPending().
    } finally {
      _inFlight.remove(id);
    }
  }

  /// Dogania synchronizację wszystkich zgłoszeń z `synced = 0` (zapisanych
  /// offline albo zanim znaliśmy tożsamość zgłaszającego). Wołane przy
  /// loadIncidents, po zalogowaniu ([syncPendingFor]) i z main.dart przy
  /// powrocie appki na pierwszy plan / okresowo — tak jak SyncOutboxService,
  /// bo to jedyne praktyczne sygnały "sieć mogła wrócić".
  Future<void> retryPending() async {
    if (_reporterId == null || _reporterName == null) return;
    if (_syncRunning) return;
    _syncRunning = true;
    try {
      final List<Incident> pending;
      try {
        pending = await _repository.getUnsyncedIncidents();
      } catch (_) {
        return;
      }
      final plan = planPendingSync(pending, inFlight: _inFlight);
      var changed = false;
      for (final incident in plan.toMarkSynced) {
        await _repository.markSynced(incident.id!);
        changed = true;
      }
      for (final incident in plan.toPush) {
        await _pushOne(incident.id!, incident);
      }
      if (changed) {
        incidents = await _repository.getIncidents();
        notifyListeners();
      }
    } finally {
      _syncRunning = false;
    }
  }

  /// Woła to ekran główny po zalogowaniu, żeby dogonić synchronizację
  /// zgłoszeń zapisanych, zanim znaliśmy tożsamość zgłaszającego lub offline.
  Future<void> syncPendingFor(String reporterId, String reporterName) {
    _reporterId = reporterId;
    _reporterName = reporterName;
    return retryPending();
  }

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
