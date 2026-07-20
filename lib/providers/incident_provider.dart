import 'package:flutter/foundation.dart';

import '../data/repositories/incident_repository.dart';
import '../models/incident.dart';

class IncidentProvider extends ChangeNotifier {
  final _repository = IncidentRepository();

  List<Incident> incidents = [];
  bool isLoading = false;

  Future<void> loadIncidents() async {
    isLoading = true;
    notifyListeners();
    incidents = await _repository.getIncidents();
    isLoading = false;
    notifyListeners();
  }

  Future<void> addIncident(Incident incident) async {
    await _repository.addIncident(incident);
    await loadIncidents();
  }
}
