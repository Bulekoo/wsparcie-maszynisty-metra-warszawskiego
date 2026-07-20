import 'package:flutter/material.dart';

import '../data/repositories/schedule_repository.dart';
import '../models/obieg_type.dart';
import '../models/train_run.dart';

class RunDetailScreen extends StatelessWidget {
  final int runId;
  final _repository = ScheduleRepository();

  RunDetailScreen({super.key, required this.runId});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Szczegóły kursu')),
      body: FutureBuilder<TrainRun>(
        future: _repository.getRunWithStops(runId),
        builder: (context, runSnapshot) {
          if (!runSnapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final run = runSnapshot.data!;
          return FutureBuilder<Map<String, String>>(
            future: _repository.getStationNames(run.lineId),
            builder: (context, namesSnapshot) {
              final names = namesSnapshot.data ?? {};
              final typeLabel = run.obiegNumber.obiegType.label;
              return ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Obieg ${run.obiegNumber}'
                          '${typeLabel.isEmpty ? '' : ' ($typeLabel)'}'
                          '${run.isNight ? ' (nocny)' : ''}'
                          '${run.direction != null ? ' — ${run.direction}' : ''}',
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          '~ oznacza czas szacowany (interpolowany), nie oficjalny punkt kontrolny',
                          style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic),
                        ),
                      ],
                    ),
                  ),
                  ...run.stopTimes.map((stop) => ListTile(
                        leading: CircleAvatar(child: Text('${stop.sequence}')),
                        title: Text(names[stop.stationCode] ?? stop.stationCode),
                        subtitle: stop.note != null ? Text(stop.note!) : null,
                        trailing: stop.scheduledLabel != null
                            ? Text(
                                stop.scheduledLabel!,
                                style: stop.estimated
                                    ? const TextStyle(fontStyle: FontStyle.italic, color: Colors.grey)
                                    : null,
                              )
                            : null,
                      )),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
