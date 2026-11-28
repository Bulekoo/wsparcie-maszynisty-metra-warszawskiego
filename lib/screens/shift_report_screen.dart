import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/shift.dart';
import '../providers/auth_provider.dart';
import 'reference_profile_promotion_screen.dart';
import 'shift_smoothness_screen.dart';

class ShiftReportScreen extends StatelessWidget {
  final Shift shift;
  final bool showDriverName;

  const ShiftReportScreen({super.key, required this.shift, this.showDriverName = false});

  Color _colorForDelta(int delta) {
    final absDelta = delta.abs();
    if (absDelta <= 30) return Colors.green;
    if (delta < 0) return Colors.lightBlue;
    if (absDelta <= 300) return Colors.orange;
    return Colors.red;
  }

  String _shortDeltaLabel(int delta) {
    if (delta.abs() <= 30) return 'PUNKTUALNIE';
    final mins = delta.abs() ~/ 60;
    final secs = delta.abs() % 60;
    final sign = delta > 0 ? '+' : '-';
    return '$sign${mins}m${secs.toString().padLeft(2, '0')}s';
  }

  @override
  Widget build(BuildContext context) {
    final dateFormat = DateFormat('dd.MM.yyyy HH:mm');
    final onTime = shift.departures.where((d) => d.deltaSeconds.abs() <= 30).length;
    final late = shift.departures.where((d) => d.deltaSeconds > 30).length;
    final early = shift.departures.where((d) => d.deltaSeconds < -30).length;
    final appUser = context.watch<AuthProvider>().appUser;
    // Profil wzorcowy linii to dane konfiguracyjne aplikacji — zapisuje je
    // administrator (flaga isAdmin), niezależnie od stanowiska.
    final isAdmin = appUser?.isAdmin ?? false;
    final isOwnShift = appUser != null && appUser.uid == shift.uid;

    return Scaffold(
      appBar: AppBar(title: const Text('Raport ze zmiany')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (showDriverName) ...[
                    Text(shift.driverName,
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 4),
                  ],
                  Text('Linia ${shift.lineName}'
                      '${shift.obiegNumber != null ? ' · Obieg ${shift.obiegNumber}' : ''}'
                      '${shift.trainNumber != null ? ' · Pociąg ${shift.trainNumber}' : ''}'),
                  const SizedBox(height: 4),
                  Text('Rozpoczęto: ${dateFormat.format(shift.startedAt)}'),
                  if (shift.endedAt != null) Text('Zakończono: ${dateFormat.format(shift.endedAt!)}'),
                  if (shift.status == ShiftStatus.active)
                    const Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Text(
                        'W TRAKCIE SŁUŻBY',
                        style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (shift.preChecklistTotal != null || shift.postChecklistTotal != null) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Checklisty', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    if (shift.preChecklistTotal != null)
                      Text('Przed służbą: ${shift.preChecklistDone}/${shift.preChecklistTotal}'),
                    if (shift.postChecklistTotal != null)
                      Text('Po służbie: ${shift.postChecklistDone}/${shift.postChecklistTotal}'),
                  ],
                ),
              ),
            ),
          ],
          if (shift.instructorNotes != null && shift.instructorNotes!.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Dodatkowe informacje', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    Text(shift.instructorNotes!),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Podsumowanie punktualności', style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Text('Potwierdzonych odjazdów: ${shift.departures.length}'),
                  Text('Punktualnie: $onTime · Opóźnienia: $late · Wyprzedzenia: $early'),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => ShiftSmoothnessScreen(shift: shift)),
                    ),
                    icon: const Icon(Icons.show_chart),
                    label: const Text('Płynność jazdy'),
                  ),
                  if (isAdmin && isOwnShift) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => ReferenceProfilePromotionScreen(shift: shift)),
                      ),
                      icon: const Icon(Icons.route),
                      label: const Text('Zapisz jako profil wzorcowy'),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text('Wykaz przejazdów (${shift.departures.length})',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          if (shift.departures.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('Brak potwierdzonych odjazdów.'),
            )
          else
            ...shift.departures.map((d) => ListTile(
                  title: Text(d.stationName),
                  subtitle: Text('Rozkład: ${d.scheduledLabel ?? '—'} · Rzeczywisty: ${d.actualLabel}'),
                  trailing: Text(
                    _shortDeltaLabel(d.deltaSeconds),
                    style: TextStyle(fontWeight: FontWeight.bold, color: _colorForDelta(d.deltaSeconds)),
                  ),
                )),
          const SizedBox(height: 20),
          Text('Usterki i zgłoszenia (${shift.incidents.length})',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          if (shift.incidents.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('Brak zgłoszeń podczas tej zmiany.'),
            )
          else
            ...shift.incidents.map((i) => Card(
                  child: ListTile(
                    leading: const Icon(Icons.report_problem, color: Colors.orangeAccent),
                    title: Text('${i.categoryLabel} · ${i.severityLabel}'),
                    subtitle: Text('${i.location}\n${i.description}'),
                    isThreeLine: true,
                    trailing: Text(DateFormat('HH:mm').format(i.timestamp)),
                  ),
                )),
        ],
      ),
    );
  }
}
