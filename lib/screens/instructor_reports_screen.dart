import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/repositories/shift_repository.dart';
import '../models/shift.dart';
import '../providers/shift_provider.dart';
import 'shift_report_screen.dart';

/// Podgląd zmian (i raportów z nich) wszystkich maszynistów z linii, którą
/// instruktor aktualnie nadzoruje (wybraną przy "Rozpocznij służbę").
class InstructorReportsScreen extends StatefulWidget {
  const InstructorReportsScreen({super.key});

  @override
  State<InstructorReportsScreen> createState() => _InstructorReportsScreenState();
}

class _InstructorReportsScreenState extends State<InstructorReportsScreen> {
  final _repository = ShiftRepository();
  List<Shift>? _shifts;
  String? _error;
  String? _loadedForLine;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final lineName = context.watch<ShiftProvider>().activeShift?.lineName;
    if (lineName != null && lineName != _loadedForLine) {
      _loadedForLine = lineName;
      _load(lineName);
    }
  }

  Future<void> _load(String lineName) async {
    try {
      final shifts = await _repository.getShiftsForLine(lineName);
      if (!mounted) return;
      setState(() => _shifts = shifts);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Nie udało się pobrać raportów');
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeShift = context.watch<ShiftProvider>().activeShift;
    final shifts = _shifts;

    return Scaffold(
      appBar: AppBar(title: const Text('Zgłoszenia maszynistów')),
      body: activeShift == null
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Rozpocznij służbę i wybierz linię na ekranie głównym, żeby zobaczyć '
                  'raporty maszynistów z tej linii.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : _error != null
              ? Center(child: Text(_error!))
              : shifts == null
                  ? const Center(child: CircularProgressIndicator())
                  : shifts.isEmpty
                      ? Center(child: Text('Brak zmian na linii ${activeShift.lineName}.'))
                      : ListView.builder(
                          itemCount: shifts.length,
                          itemBuilder: (context, index) {
                            final shift = shifts[index];
                            return ListTile(
                              leading: Icon(
                                shift.status == ShiftStatus.active
                                    ? Icons.play_circle
                                    : Icons.check_circle,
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
                        ),
    );
  }
}
