import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/incident.dart';
import '../services/incident_sync_service.dart';

/// Przegląd zgłoszeń usterek/incydentów od wszystkich maszynistów —
/// wczytywany ze współdzielonego Firestore (nie lokalnego SQLite), więc
/// jest widoczny niezależnie od tego, z jakiego urządzenia zgłoszenie wysłano.
class InstructorReportsScreen extends StatefulWidget {
  const InstructorReportsScreen({super.key});

  @override
  State<InstructorReportsScreen> createState() => _InstructorReportsScreenState();
}

class _InstructorReportsScreenState extends State<InstructorReportsScreen> {
  final _syncService = IncidentSyncService();
  late Future<List<Incident>> _future;

  @override
  void initState() {
    super.initState();
    _future = _syncService.fetchAll();
  }

  Future<void> _refresh() async {
    setState(() => _future = _syncService.fetchAll());
    await _future;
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
    final dateFormat = DateFormat('dd.MM.yyyy HH:mm');

    return Scaffold(
      appBar: AppBar(title: const Text('Zgłoszenia maszynistów')),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: FutureBuilder<List<Incident>>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return ListView(
                children: const [
                  Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Nie udało się pobrać zgłoszeń. Sprawdź połączenie i spróbuj ponownie '
                      '(przeciągnij listę w dół).',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              );
            }
            final incidents = snapshot.data ?? [];
            if (incidents.isEmpty) {
              return ListView(
                children: const [
                  Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('Brak zgłoszeń', textAlign: TextAlign.center),
                  ),
                ],
              );
            }
            return ListView.builder(
              itemCount: incidents.length,
              itemBuilder: (context, index) {
                final incident = incidents[index];
                return ListTile(
                  leading: CircleAvatar(
                    backgroundColor: _colorFor(incident.severity).withValues(alpha: 0.2),
                    child: Icon(_iconFor(incident.category), color: _colorFor(incident.severity)),
                  ),
                  title: Text(
                    '${incident.category.label}'
                    '${incident.reporterName != null ? ' — ${incident.reporterName}' : ''}',
                  ),
                  subtitle: Text('${incident.location}\n${incident.description}'),
                  isThreeLine: true,
                  trailing: Text(dateFormat.format(incident.timestamp)),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
