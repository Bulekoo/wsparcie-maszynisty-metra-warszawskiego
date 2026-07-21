import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/repositories/shift_repository.dart';
import '../models/fleet_train.dart';
import '../models/incident.dart';
import '../models/shift.dart';
import '../providers/shift_provider.dart';
import '../services/incident_sync_service.dart';
import 'shift_report_screen.dart';

/// Panel instruktora/administratora: zakładka "Zmiany" pokazuje zmiany (i
/// raporty z nich) maszynistów z linii, którą instruktor aktualnie nadzoruje
/// (wybraną przy "Rozpocznij służbę"); zakładka "Usterki" pokazuje wszystkie
/// zgłoszenia usterek/incydentów wczytane ze współdzielonego Firestore
/// (nie lokalnego SQLite), więc jest widoczna niezależnie od tego, z jakiego
/// urządzenia zgłoszenie wysłano i czy instruktor ma akurat aktywną służbę.
class InstructorReportsScreen extends StatefulWidget {
  const InstructorReportsScreen({super.key});

  @override
  State<InstructorReportsScreen> createState() => _InstructorReportsScreenState();
}

class _InstructorReportsScreenState extends State<InstructorReportsScreen> {
  final _shiftRepository = ShiftRepository();
  List<Shift>? _shifts;
  String? _shiftsError;
  String? _loadedForLine;

  final _syncService = IncidentSyncService();
  late Future<List<Incident>> _incidentsFuture;

  @override
  void initState() {
    super.initState();
    _incidentsFuture = _syncService.fetchAll();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final lineName = context.watch<ShiftProvider>().activeShift?.lineName;
    if (lineName != null && lineName != _loadedForLine) {
      _loadedForLine = lineName;
      _loadShifts(lineName);
    }
  }

  Future<void> _loadShifts(String lineName) async {
    try {
      final shifts = await _shiftRepository.getShiftsForLine(lineName);
      if (!mounted) return;
      setState(() => _shifts = shifts);
    } catch (e) {
      if (!mounted) return;
      setState(() => _shiftsError = 'Nie udało się pobrać raportów');
    }
  }

  Future<void> _refreshIncidents() async {
    setState(() => _incidentsFuture = _syncService.fetchAll());
    await _incidentsFuture;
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

  String? _trainInfo(Incident incident) {
    if (!incident.isRollingStockFault || incident.trainNumber == null) return null;
    final modelLabel = FleetModelGroup.knownLabels[incident.trainModelGroup] ?? incident.trainModelGroup;
    final carsPart = incident.affectedCars.isNotEmpty
        ? ' · ${incident.affectedCars.length == 1 ? 'wagon' : 'wagony'} ${incident.affectedCars.join(', ')}'
        : '';
    final faultPart = incident.faultCode != null ? ' · kategoria ${incident.faultCode}' : '';
    return 'Skład ${incident.trainNumber} ($modelLabel)$carsPart$faultPart';
  }

  Widget _buildShiftsTab(BuildContext context) {
    final activeShift = context.watch<ShiftProvider>().activeShift;
    final shifts = _shifts;

    if (activeShift == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Rozpocznij służbę i wybierz linię na ekranie głównym, żeby zobaczyć '
            'raporty maszynistów z tej linii.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    if (_shiftsError != null) {
      return Center(child: Text(_shiftsError!));
    }
    if (shifts == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (shifts.isEmpty) {
      return Center(child: Text('Brak zmian na linii ${activeShift.lineName}.'));
    }
    return ListView.builder(
      itemCount: shifts.length,
      itemBuilder: (context, index) {
        final shift = shifts[index];
        return ListTile(
          leading: Icon(
            shift.status == ShiftStatus.active ? Icons.play_circle : Icons.check_circle,
            color: shift.status == ShiftStatus.active ? Colors.green : Colors.grey,
          ),
          title: Text(shift.driverName),
          subtitle: Text(
            'Linia ${shift.lineName}'
            '${shift.obiegNumber != null ? ' · Obieg ${shift.obiegNumber}' : ''}'
            '${shift.trainNumber != null ? ' · Pociąg ${shift.trainNumber}' : ''}'
            '\n${DateFormat('dd.MM.yyyy HH:mm').format(shift.startedAt)}',
          ),
          isThreeLine: true,
          trailing: shift.incidents.isNotEmpty
              ? Badge(
                  label: Text('${shift.incidents.length}'),
                  child: const Icon(Icons.report_problem, color: Colors.orangeAccent),
                )
              : null,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ShiftReportScreen(shift: shift, showDriverName: true),
            ),
          ),
        );
      },
    );
  }

  Widget _buildIncidentsTab(BuildContext context) {
    final dateFormat = DateFormat('dd.MM.yyyy HH:mm');

    return RefreshIndicator(
      onRefresh: _refreshIncidents,
      child: FutureBuilder<List<Incident>>(
        future: _incidentsFuture,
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
              final trainInfo = _trainInfo(incident);
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: _colorFor(incident.severity).withValues(alpha: 0.2),
                  child: Icon(_iconFor(incident.category), color: _colorFor(incident.severity)),
                ),
                title: Text(
                  '${incident.category.label}'
                  '${incident.reporterName != null ? ' — ${incident.reporterName}' : ''}',
                ),
                subtitle: Text(
                  '${incident.location}'
                  '${trainInfo != null ? '\n$trainInfo' : ''}'
                  '\n${incident.description}',
                ),
                isThreeLine: true,
                trailing: Text(dateFormat.format(incident.timestamp)),
              );
            },
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Zgłoszenia maszynistów'),
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Zmiany'),
              Tab(text: 'Usterki'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildShiftsTab(context),
            _buildIncidentsTab(context),
          ],
        ),
      ),
    );
  }
}
