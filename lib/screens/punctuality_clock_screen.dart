import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/day_type.dart';
import '../models/obieg_type.dart';
import '../models/stop_time.dart';
import '../models/train_run.dart';
import '../providers/schedule_provider.dart';

class PunctualityClockScreen extends StatefulWidget {
  const PunctualityClockScreen({super.key});

  @override
  State<PunctualityClockScreen> createState() => _PunctualityClockScreenState();
}

class _PunctualityClockScreenState extends State<PunctualityClockScreen> {
  Timer? _timer;
  DateTime _now = DateTime.now();
  TrainRun? _selectedRun;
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

  /// Różnica kołowa (w sekundach) między teraz a godziną z rozkładu,
  /// uwzględniająca kursy przechodzące przez północ.
  int _circularDelta(int scheduled) {
    var delta = _nowSeconds - (scheduled % 86400);
    if (delta > 43200) delta -= 86400;
    if (delta < -43200) delta += 86400;
    return delta;
  }

  int? get _deltaSeconds {
    final stop = _selectedStop;
    if (stop == null || stop.scheduledSeconds == null) return null;
    return _circularDelta(stop.scheduledSeconds!);
  }

  String get _clockLabel {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(_now.hour)}:${two(_now.minute)}:${two(_now.second)}';
  }

  /// Wybiera "aktualny" kurs danego obiegu: ostatni, który już się rozpoczął
  /// (z tolerancją na kursy nocne przechodzące przez północ), a jeśli żaden
  /// się jeszcze nie zaczął — pierwszy kurs dnia.
  TrainRun? _autoSelectRun(List<TrainRun> runs) {
    if (runs.isEmpty) return null;
    final serviceNow = _nowSeconds < 3 * 3600 ? _nowSeconds + 86400 : _nowSeconds;
    TrainRun? best;
    for (final run in runs) {
      final start = run.startSeconds;
      if (start == null) continue;
      if (start <= serviceNow) {
        best = run;
      }
    }
    return best ?? runs.first;
  }

  void _onObiegSelected(ScheduleProvider schedule, String obiegNumber) async {
    await schedule.selectObieg(obiegNumber);
    final autoRun = _autoSelectRun(schedule.runsForObieg);
    setState(() {
      _selectedRun = autoRun;
      _selectedStop = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final schedule = context.watch<ScheduleProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('Zegar punktualności')),
      body: Column(
        children: [
          _buildPickers(schedule),
          if (schedule.runsForObieg.length > 1) _buildRunPicker(schedule),
          if (_selectedRun != null && _selectedStop != null)
            _buildContextStrip(_selectedRun!.stopTimes, schedule),
          const Divider(height: 1),
          Expanded(
            child: _selectedRun == null
                ? const Center(child: Text('Wybierz linię, typ dnia i obieg'))
                : _buildStopList(_selectedRun!.stopTimes, schedule),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(child: _buildClockPanel()),
    );
  }

  Widget _buildPickers(ScheduleProvider schedule) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  decoration: const InputDecoration(labelText: 'Linia'),
                  initialValue: schedule.selectedLineId,
                  items: schedule.lines
                      .map((l) => DropdownMenuItem(value: l.id, child: Text(l.name)))
                      .toList(),
                  onChanged: (lineId) async {
                    if (lineId == null) return;
                    await schedule.selectLine(lineId);
                    setState(() {
                      _selectedRun = null;
                      _selectedStop = null;
                    });
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<DayType>(
                  decoration: const InputDecoration(labelText: 'Typ dnia'),
                  initialValue: schedule.selectedDayType,
                  items: DayType.values
                      .map((d) => DropdownMenuItem(value: d, child: Text(d.label)))
                      .toList(),
                  onChanged: (dayType) async {
                    if (dayType == null) return;
                    await schedule.selectDayType(dayType);
                    setState(() {
                      _selectedRun = null;
                      _selectedStop = null;
                    });
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            decoration: const InputDecoration(labelText: 'Obieg'),
            initialValue: schedule.selectedObiegNumber,
            items: schedule.obiegNumbers
                .map((o) => DropdownMenuItem(
                      value: o.obiegNumber,
                      child: Text(_obiegLabel(o.obiegNumber, o.hasNight)),
                    ))
                .toList(),
            onChanged: schedule.selectedLineId == null
                ? null
                : (obiegNumber) {
                    if (obiegNumber != null) _onObiegSelected(schedule, obiegNumber);
                  },
          ),
        ],
      ),
    );
  }

  Widget _buildRunPicker(ScheduleProvider schedule) {
    return SizedBox(
      height: 48,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: schedule.runsForObieg.length,
        itemBuilder: (context, index) {
          final run = schedule.runsForObieg[index];
          final isSelected = run == _selectedRun;
          final startLabel = run.stopTimes
              .firstWhere((s) => s.scheduledSeconds != null,
                  orElse: () => run.stopTimes.first)
              .scheduledLabel;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text('${startLabel ?? '?'}${run.isNight ? ' 🌙' : ''}'),
              selected: isSelected,
              onSelected: (_) => setState(() {
                _selectedRun = run;
                _selectedStop = null;
              }),
            ),
          );
        },
      ),
    );
  }

  static const _contextLabels = [
    'Poprzednia stacja',
    'Aktualna stacja',
    'Następna stacja',
    'Jeszcze następna',
    'Jeszcze następna',
  ];

  Widget _buildContextStrip(List<StopTime> stops, ScheduleProvider schedule) {
    final selected = _selectedStop!;
    final currentIndex = stops.indexWhere((s) => s.sequence == selected.sequence);
    if (currentIndex == -1) return const SizedBox.shrink();

    // Okno 5 stacji: 1 poprzednia, aktualna, 3 kolejne.
    final windowStart = currentIndex - 1;

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
      child: Row(
        children: List.generate(5, (i) {
          final stopIndex = windowStart + i;
          final isCurrent = i == 1;
          if (stopIndex < 0 || stopIndex >= stops.length) {
            return const Expanded(child: SizedBox());
          }
          final stop = stops[stopIndex];
          return Expanded(
            child: GestureDetector(
              onTap: stop.scheduledSeconds != null
                  ? () => setState(() => _selectedStop = stop)
                  : null,
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 2),
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                decoration: BoxDecoration(
                  color: isCurrent
                      ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.25)
                      : null,
                  borderRadius: BorderRadius.circular(8),
                  border: isCurrent
                      ? Border.all(color: Theme.of(context).colorScheme.primary, width: 1.5)
                      : null,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _contextLabels[i],
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 10, color: Colors.grey),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      schedule.stationName(stop.stationCode),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: isCurrent ? 13 : 12,
                        fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                    if (stop.scheduledLabel != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        stop.scheduledLabel!,
                        style: TextStyle(
                          fontSize: 11,
                          fontStyle: stop.estimated ? FontStyle.italic : FontStyle.normal,
                          color: stop.estimated ? Colors.grey : null,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildStopList(List<StopTime> stops, ScheduleProvider schedule) {
    return ListView.builder(
      itemCount: stops.length,
      itemBuilder: (context, index) {
        final stop = stops[index];
        final isSelected = _selectedStop?.id == stop.id && _selectedStop?.sequence == stop.sequence;
        final hasTime = stop.scheduledSeconds != null;
        return ListTile(
          selected: isSelected,
          enabled: hasTime,
          leading: CircleAvatar(child: Text('${stop.sequence}')),
          title: Text(schedule.stationName(stop.stationCode)),
          subtitle: stop.note != null ? Text(stop.note!) : null,
          trailing: hasTime
              ? Text(
                  stop.scheduledLabel!,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontStyle: stop.estimated ? FontStyle.italic : FontStyle.normal,
                    color: stop.estimated ? Colors.grey : null,
                  ),
                )
              : null,
          onTap: hasTime ? () => setState(() => _selectedStop = stop) : null,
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
              'Odjazd wg rozkładu: ${_selectedStop!.scheduledLabel}',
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

  String _obiegLabel(String obiegNumber, bool hasNight) {
    final typeLabel = obiegNumber.obiegType.label;
    final suffix = typeLabel.isEmpty ? '' : ' ($typeLabel)';
    return '$obiegNumber$suffix${hasNight ? ' 🌙' : ''}';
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
