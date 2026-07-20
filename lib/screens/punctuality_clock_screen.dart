import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/stop_time.dart';
import '../providers/schedule_provider.dart';

class PunctualityClockScreen extends StatefulWidget {
  const PunctualityClockScreen({super.key});

  @override
  State<PunctualityClockScreen> createState() => _PunctualityClockScreenState();
}

class _PunctualityClockScreenState extends State<PunctualityClockScreen> {
  Timer? _timer;
  DateTime _now = DateTime.now();
  StopTime? _selectedStop;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  int get _nowSeconds => _now.hour * 3600 + _now.minute * 60 + _now.second;

  int? get _deltaSeconds {
    final stop = _selectedStop;
    if (stop == null) return null;
    return _nowSeconds - stop.scheduledMinutes * 60;
  }

  String get _clockLabel {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(_now.hour)}:${two(_now.minute)}:${two(_now.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final schedule = context.watch<ScheduleProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('Zegar punktualności')),
      body: Column(
        children: [
          _buildLineAndRunPickers(schedule),
          const Divider(height: 1),
          Expanded(
            child: schedule.selectedRun == null
                ? const Center(child: Text('Wybierz linię i kurs, aby zobaczyć rozkład'))
                : _buildStopList(schedule.selectedRun!.stopTimes),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(child: _buildClockPanel()),
    );
  }

  Widget _buildLineAndRunPickers(ScheduleProvider schedule) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Expanded(
            child: DropdownButtonFormField<int>(
              decoration: const InputDecoration(labelText: 'Linia'),
              items: schedule.lines
                  .map((l) => DropdownMenuItem(value: l.id, child: Text(l.name)))
                  .toList(),
              onChanged: (lineId) {
                if (lineId != null) {
                  setState(() => _selectedStop = null);
                  schedule.selectLine(lineId);
                }
              },
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: DropdownButtonFormField<int>(
              decoration: const InputDecoration(labelText: 'Kurs'),
              items: schedule.runsForSelectedLine
                  .map((r) => DropdownMenuItem(
                      value: r.id, child: Text('${r.runNumber} (${r.direction})')))
                  .toList(),
              onChanged: (runId) {
                if (runId != null) {
                  setState(() => _selectedStop = null);
                  schedule.selectRun(runId);
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStopList(List<StopTime> stops) {
    return ListView.builder(
      itemCount: stops.length,
      itemBuilder: (context, index) {
        final stop = stops[index];
        final isSelected = _selectedStop?.id == stop.id;
        return ListTile(
          selected: isSelected,
          leading: CircleAvatar(child: Text('${stop.sequence}')),
          title: Text(stop.stopName),
          trailing: Text(stop.scheduledLabel,
              style: const TextStyle(fontWeight: FontWeight.bold)),
          onTap: () => setState(() => _selectedStop = stop),
        );
      },
    );
  }

  Widget _buildClockPanel() {
    final delta = _deltaSeconds;
    final color = _colorForDelta(delta);
    final label = _labelForDelta(delta);

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        border: Border(top: BorderSide(color: color, width: 2)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _clockLabel,
            style: const TextStyle(
              fontSize: 48,
              fontWeight: FontWeight.bold,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(height: 8),
          if (_selectedStop != null) ...[
            Text(
              'Odjazd wg rozkładu: ${_selectedStop!.scheduledLabel} — ${_selectedStop!.stopName}',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: color),
            ),
          ] else
            const Text('Wybierz aktualny przystanek z listy powyżej'),
        ],
      ),
    );
  }

  Color _colorForDelta(int? delta) {
    if (delta == null) return Colors.grey;
    final absDelta = delta.abs();
    if (absDelta <= 30) return Colors.green;
    if (delta < 0) return Colors.lightBlue;
    if (absDelta <= 300) return Colors.orange;
    return Colors.red;
  }

  String _labelForDelta(int? delta) {
    if (delta == null) return '';
    if (delta.abs() <= 30) return 'PUNKTUALNIE';
    final mins = delta.abs() ~/ 60;
    final secs = delta.abs() % 60;
    final timeLabel = '${mins}m ${secs.toString().padLeft(2, '0')}s';
    return delta > 0 ? 'OPÓŹNIENIE $timeLabel' : 'WYPRZEDZENIE $timeLabel';
  }
}
