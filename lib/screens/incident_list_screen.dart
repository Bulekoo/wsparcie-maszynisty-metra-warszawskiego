import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/fleet_train.dart';
import '../models/incident.dart';
import '../providers/incident_provider.dart';

class IncidentListScreen extends StatelessWidget {
  const IncidentListScreen({super.key});

  String? _trainInfo(Incident incident) {
    if (!incident.isRollingStockFault || incident.trainNumber == null) return null;
    final modelLabel = FleetModelGroup.knownLabels[incident.trainModelGroup] ?? incident.trainModelGroup;
    final carsPart = incident.affectedCars.isNotEmpty
        ? ' · ${incident.affectedCars.length == 1 ? 'wagon' : 'wagony'} ${incident.affectedCars.join(', ')}'
        : '';
    final faultPart = incident.faultCode != null ? ' · kategoria ${incident.faultCode}' : '';
    return 'Skład ${incident.trainNumber} ($modelLabel)$carsPart$faultPart';
  }

  IconData _iconFor(IncidentCategory category) {
    switch (category) {
      case IncidentCategory.technical:
        return Icons.build;
      case IncidentCategory.event:
        return Icons.warning_amber;
      case IncidentCategory.passenger:
        return Icons.person;
      case IncidentCategory.other:
        return Icons.info;
    }
  }

  Color _colorFor(IncidentSeverity severity) {
    switch (severity) {
      case IncidentSeverity.low:
        return Colors.green;
      case IncidentSeverity.medium:
        return Colors.orange;
      case IncidentSeverity.high:
        return Colors.red;
    }
  }

  @override
  Widget build(BuildContext context) {
    final incidentProvider = context.watch<IncidentProvider>();
    final dateFormat = DateFormat('dd.MM.yyyy HH:mm');

    return Scaffold(
      appBar: AppBar(title: const Text('Historia zgłoszeń')),
      body: incidentProvider.incidents.isEmpty
          ? const Center(child: Text('Brak zgłoszeń'))
          : ListView.builder(
              itemCount: incidentProvider.incidents.length,
              itemBuilder: (context, index) {
                final incident = incidentProvider.incidents[index];
                final trainInfo = _trainInfo(incident);
                return ListTile(
                  leading: CircleAvatar(
                    backgroundColor: _colorFor(incident.severity).withValues(alpha: 0.2),
                    child: Icon(_iconFor(incident.category), color: _colorFor(incident.severity)),
                  ),
                  title: Text(incident.category.label),
                  subtitle: Text(
                    '${incident.location}'
                    '${trainInfo != null ? '\n$trainInfo' : ''}'
                    '\n${incident.description}',
                  ),
                  isThreeLine: true,
                  trailing: Text(dateFormat.format(incident.timestamp)),
                );
              },
            ),
    );
  }
}
