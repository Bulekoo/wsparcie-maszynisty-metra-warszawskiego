import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/fleet_train.dart';
import '../models/incident.dart';
import '../providers/incident_provider.dart';
import '../widgets/incident_edit_dialog.dart';

class IncidentListScreen extends StatelessWidget {
  const IncidentListScreen({super.key});

  String? _trainInfo(Incident incident) {
    if (!incident.isRollingStockFault || incident.trainNumber == null) {
      return null;
    }
    final modelLabel =
        FleetModelGroup.knownLabels[incident.trainModelGroup] ??
        incident.trainModelGroup;
    final carsPart = incident.affectedCars.isNotEmpty
        ? ' · ${incident.affectedCars.length == 1 ? 'wagon' : 'wagony'} ${incident.affectedCars.join(', ')}'
        : '';
    final faultPart = incident.faultCode != null
        ? ' · kategoria ${incident.faultCode}'
        : '';
    return 'Skład ${incident.trainNumber} ($modelLabel)$carsPart$faultPart';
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

  Future<void> _edit(BuildContext context, Incident incident) async {
    final edited = await showIncidentEditDialog(context, incident);
    if (edited == null) return;
    if (!context.mounted) return;
    await context.read<IncidentProvider>().updateIncident(edited);
  }

  Future<void> _confirmDelete(BuildContext context, Incident incident) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Usunąć zgłoszenie?'),
        content: const Text('Tej operacji nie można cofnąć.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Usuń'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    await context.read<IncidentProvider>().deleteIncident(incident);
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
                    backgroundColor: _colorFor(
                      incident.severity,
                    ).withValues(alpha: 0.2),
                    child: Icon(
                      incident.category.icon,
                      color: _colorFor(incident.severity),
                    ),
                  ),
                  title: Text(incident.category.label),
                  subtitle: Text(
                    '${incident.location}'
                    '${trainInfo != null ? '\n$trainInfo' : ''}'
                    '\n${incident.description}',
                  ),
                  isThreeLine: true,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(dateFormat.format(incident.timestamp)),
                      // Wpisy "usunięcie usterki" z książki pokładowej (patrz
                      // Incident.isResolution) to zapis zdarzenia, nie zgłoszenie
                      // do poprawiania — bez menu edycji/usunięcia.
                      if (!incident.isResolution)
                        PopupMenuButton<String>(
                          onSelected: (value) {
                            if (value == 'edit') {
                              _edit(context, incident);
                            } else if (value == 'delete') {
                              _confirmDelete(context, incident);
                            }
                          },
                          itemBuilder: (context) => const [
                            PopupMenuItem(value: 'edit', child: Text('Edytuj')),
                            PopupMenuItem(value: 'delete', child: Text('Usuń')),
                          ],
                        ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
