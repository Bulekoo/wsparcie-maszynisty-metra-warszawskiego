import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/train_run.dart';
import '../providers/schedule_provider.dart';
import 'run_detail_screen.dart';

class SchedulesScreen extends StatelessWidget {
  const SchedulesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final schedule = context.watch<ScheduleProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('Rozkłady i trasy')),
      body: schedule.isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'Dane przykładowe — przed użyciem operacyjnym podmień na oficjalny rozkład.',
                    style: TextStyle(fontStyle: FontStyle.italic, fontSize: 12),
                  ),
                ),
                ...schedule.lines.map((line) => Card(
                      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: ExpansionTile(
                        title: Text(line.name,
                            style: const TextStyle(fontWeight: FontWeight.bold)),
                        children: [
                          FutureBuilder<List<TrainRun>>(
                            future: schedule.runsForLine(line.id!),
                            builder: (context, snapshot) {
                              if (!snapshot.hasData) {
                                return const Padding(
                                  padding: EdgeInsets.all(16),
                                  child: Center(child: CircularProgressIndicator()),
                                );
                              }
                              return Column(
                                children: snapshot.data!
                                    .map((run) => ListTile(
                                          title: Text('Kurs ${run.runNumber}'),
                                          subtitle: Text(run.direction),
                                          trailing: const Icon(Icons.chevron_right),
                                          onTap: () => Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                              builder: (_) =>
                                                  RunDetailScreen(runId: run.id!),
                                            ),
                                          ),
                                        ))
                                    .toList(),
                              );
                            },
                          ),
                        ],
                      ),
                    )),
              ],
            ),
    );
  }
}
