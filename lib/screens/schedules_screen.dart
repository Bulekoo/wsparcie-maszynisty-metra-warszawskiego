import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/day_type.dart';
import '../models/obieg_type.dart';
import '../models/train_run.dart';
import '../providers/schedule_provider.dart';
import 'run_detail_screen.dart';

class SchedulesScreen extends StatefulWidget {
  const SchedulesScreen({super.key});

  @override
  State<SchedulesScreen> createState() => _SchedulesScreenState();
}

class _SchedulesScreenState extends State<SchedulesScreen> {
  @override
  Widget build(BuildContext context) {
    final schedule = context.watch<ScheduleProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('Rozkłady i trasy')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<int>(
                    decoration: const InputDecoration(labelText: 'Linia'),
                    initialValue: schedule.selectedLineId,
                    items: schedule.lines
                        .map((l) => DropdownMenuItem(value: l.id, child: Text(l.name)))
                        .toList(),
                    onChanged: (lineId) {
                      if (lineId != null) schedule.selectLine(lineId);
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<DayType>(
                    decoration: const InputDecoration(labelText: 'Typ dnia'),
                    initialValue: schedule.selectedDayType,
                    isExpanded: true,
                    items: DayType.values
                        .map((d) => DropdownMenuItem(
                              value: d,
                              child: Text(d.label, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    onChanged: (dayType) {
                      if (dayType != null) schedule.selectDayType(dayType);
                    },
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: schedule.selectedLineId == null
                ? const Center(child: Text('Wybierz linię i typ dnia'))
                : ListView.builder(
                    itemCount: schedule.obiegNumbers.length,
                    itemBuilder: (context, index) {
                      final o = schedule.obiegNumbers[index];
                      final typeLabel = o.obiegNumber.obiegType.label;
                      return ExpansionTile(
                        title: Text(
                          'Obieg ${o.obiegNumber}'
                          '${typeLabel.isEmpty ? '' : ' ($typeLabel)'}'
                          '${o.hasNight ? ' 🌙' : ''}',
                        ),
                        onExpansionChanged: (expanded) {
                          if (expanded) schedule.selectObieg(o.obiegNumber);
                        },
                        children: schedule.selectedObiegNumber == o.obiegNumber
                            ? schedule.runsForObieg
                                .map((run) => _RunTile(run: run))
                                .toList()
                            : const [Padding(
                                padding: EdgeInsets.all(16),
                                child: Center(child: CircularProgressIndicator()),
                              )],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _RunTile extends StatelessWidget {
  final TrainRun run;
  const _RunTile({required this.run});

  @override
  Widget build(BuildContext context) {
    final schedule = context.read<ScheduleProvider>();
    final stops = run.stopTimes;
    String label(int index) {
      final stop = stops[index];
      return stop.scheduledLabel ?? schedule.stationName(stop.stationCode);
    }

    final startLabel = stops.isNotEmpty ? label(0) : '?';
    final endLabel = stops.isNotEmpty ? label(stops.length - 1) : '?';
    return ListTile(
      leading: Icon(run.isNight ? Icons.nightlight_round : Icons.train),
      title: Text('$startLabel → $endLabel'),
      subtitle: run.direction != null ? Text(run.direction!) : null,
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => RunDetailScreen(runId: run.id!)),
      ),
    );
  }
}
