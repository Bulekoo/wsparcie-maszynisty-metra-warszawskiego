import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/departure_confirmation_repository.dart';
import '../data/repositories/schedule_repository.dart';
import '../models/day_type.dart';
import '../models/metro_line.dart';
import '../models/obieg_type.dart';
import '../models/run_confirmation.dart';
import '../models/station.dart';
import '../models/train_run.dart';
import '../providers/schedule_provider.dart';
import '../services/run_confirmation_sync_service.dart';

/// Symulacja ruchu pociągów na wybranej linii "na żywo": pozycje kursów są
/// szacowane wg rozkładu, a gdy ktoś (na dowolnym urządzeniu) potwierdzi
/// odjazd z przystanku na Zegarze punktualności, korygujemy pozycję tego
/// kursu o zgłoszone opóźnienie/wyprzedzenie. Kursy identyfikujemy
/// naturalnym kluczem (linia/typ dnia/obieg/godzina startu), bo lokalne id
/// z SQLite różnią się między urządzeniami — patrz [RunConfirmation].
class TrafficSituationScreen extends StatefulWidget {
  const TrafficSituationScreen({super.key});

  @override
  State<TrafficSituationScreen> createState() => _TrafficSituationScreenState();
}

class _ActiveTrain {
  final TrainRun run;
  final double position; // indeks stacji na linii, może być ułamkowy (między stacjami)
  final int deltaSeconds;
  final bool movingForward;
  final RunConfirmation? lastConfirmation;

  _ActiveTrain({
    required this.run,
    required this.position,
    required this.deltaSeconds,
    required this.movingForward,
    required this.lastConfirmation,
  });

  bool get hasLiveConfirmation => lastConfirmation != null;
}

class _TrafficSituationScreenState extends State<TrafficSituationScreen> {
  static const _stationSpacing = 64.0;
  static const _topLaneHeight = 44.0;
  static const _trackHeight = 56.0;
  static const _bottomLaneHeight = 44.0;

  final _scheduleRepository = ScheduleRepository();
  final _syncService = RunConfirmationSyncService();

  int? _lineId;
  List<Station> _stations = [];
  List<TrainRun> _candidateRuns = [];
  List<RunConfirmation> _confirmations = [];
  bool _isLoading = false;
  Timer? _tickTimer;
  StreamSubscription<List<RunConfirmation>>? _confirmationsSub;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
    _tickTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _confirmationsSub?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    final schedule = context.read<ScheduleProvider>();
    if (schedule.lines.isEmpty) await schedule.loadLines();
    if (!mounted || schedule.lines.isEmpty) return;
    await _selectLine(schedule.lines.first);
  }

  Future<void> _selectLine(MetroLine line) async {
    setState(() {
      _lineId = line.id;
      _isLoading = true;
    });
    final stations = await _scheduleRepository.getStations(line.id!);
    final runs = await _loadCandidateRuns(line.id!);
    if (!mounted) return;
    setState(() {
      _stations = stations;
      _candidateRuns = runs;
      _isLoading = false;
    });

    await _confirmationsSub?.cancel();
    _confirmationsSub = _syncService
        .watchToday(line: line.name, confirmationDate: DepartureConfirmationRepository.todayKey())
        .listen((confirmations) {
      if (!mounted) return;
      setState(() => _confirmations = confirmations);
    }, onError: (_) {});
  }

  /// Kursy nocne bywają zapisane w rozkładzie poprzedniego typu dnia (np.
  /// kurs z piątkowej nocy kończący się kilka minut po północy w sobotę) —
  /// tuż po północy dociągamy więc też wczorajszy typ dnia, żeby taki kurs
  /// nie zniknął z widoku, zanim faktycznie się skończy.
  Future<List<TrainRun>> _loadCandidateRuns(int lineId) async {
    final now = DateTime.now();
    final todayType = DayTypeCode.fromDate(now);
    final runs = await _scheduleRepository.getAllRunsForDay(lineId, todayType.code);
    if (now.hour < 1) {
      final yesterdayType = DayTypeCode.fromDate(now.subtract(const Duration(days: 1)));
      if (yesterdayType != todayType) {
        runs.addAll(await _scheduleRepository.getAllRunsForDay(lineId, yesterdayType.code));
      }
    }
    return runs;
  }

  List<_ActiveTrain> get _activeTrains {
    if (_stations.isEmpty) return [];
    final stationIndex = {for (var i = 0; i < _stations.length; i++) _stations[i].code: i};

    final confirmationsByRun = <String, List<RunConfirmation>>{};
    for (final c in _confirmations) {
      final key = '${c.dayType}|${c.obiegNumber}|${c.isNight}|${c.runStartSeconds}';
      confirmationsByRun.putIfAbsent(key, () => []).add(c);
    }

    final result = <_ActiveTrain>[];
    for (final run in _candidateRuns) {
      if (run.startSeconds == null) continue;
      final key = '${run.dayType}|${run.obiegNumber}|${run.isNight}|${run.startSeconds}';
      final active = _computeActiveTrain(run, stationIndex, confirmationsByRun[key] ?? const []);
      if (active != null) result.add(active);
    }
    return result;
  }

  /// Wyznacza aktualną pozycję kursu na linii, jeśli w tej chwili jedzie.
  /// Sekundy przystanków są normalizowane tak, by rosły monotonicznie nawet
  /// gdy kurs przechodzi przez północ (np. 23:50 -> 00:05 w rozkładzie to
  /// surowo 85800 -> 300; po normalizacji: 85800 -> 86700).
  _ActiveTrain? _computeActiveTrain(
    TrainRun run,
    Map<String, int> stationIndex,
    List<RunConfirmation> confirmations,
  ) {
    final stops = run.stopTimes.where((s) => s.scheduledSeconds != null).toList();
    if (stops.length < 2) return null;

    final normalized = <int>[];
    var offset = 0;
    int? prev;
    for (final s in stops) {
      var v = s.scheduledSeconds!;
      if (prev != null && v + offset < prev - 60) offset += 86400;
      v += offset;
      normalized.add(v);
      prev = v;
    }

    RunConfirmation? last;
    for (final c in confirmations) {
      if (last == null || c.stopSequence > last.stopSequence) last = c;
    }
    final delta = last?.deltaSeconds ?? 0;
    final estimated = normalized.map((s) => s + delta).toList();

    final rawNow = _now.hour * 3600 + _now.minute * 60 + _now.second;
    int? effectiveNow;
    for (final candidate in [rawNow, rawNow + 86400]) {
      if (candidate >= estimated.first && candidate <= estimated.last) {
        effectiveNow = candidate;
        break;
      }
    }
    if (effectiveNow == null) return null;

    var segIndex = estimated.length - 2;
    for (var i = 0; i < estimated.length - 1; i++) {
      if (effectiveNow >= estimated[i] && effectiveNow <= estimated[i + 1]) {
        segIndex = i;
        break;
      }
    }
    final segStart = estimated[segIndex];
    final segEnd = estimated[segIndex + 1];
    final frac = segEnd > segStart ? (effectiveNow - segStart) / (segEnd - segStart) : 0.0;

    final idxA = stationIndex[stops[segIndex].stationCode];
    final idxB = stationIndex[stops[segIndex + 1].stationCode];
    if (idxA == null || idxB == null) return null;

    return _ActiveTrain(
      run: run,
      position: idxA + (idxB - idxA) * frac,
      deltaSeconds: delta,
      movingForward: idxB >= idxA,
      lastConfirmation: last,
    );
  }

  Color _colorForTrain(_ActiveTrain train) {
    if (!train.hasLiveConfirmation) return Colors.grey;
    final absDelta = train.deltaSeconds.abs();
    if (absDelta <= 30) return Colors.green;
    if (train.deltaSeconds < 0) return Colors.lightBlue;
    if (absDelta <= 300) return Colors.orange;
    return Colors.red;
  }

  String _labelForTrain(_ActiveTrain train) {
    if (!train.hasLiveConfirmation) return 'Szacowane wg rozkładu';
    final abs = train.deltaSeconds.abs();
    if (abs <= 30) return 'Punktualnie';
    final mins = abs ~/ 60;
    final secs = abs % 60;
    final timeLabel = '${mins}m ${secs.toString().padLeft(2, '0')}s';
    return train.deltaSeconds > 0 ? 'Opóźnienie $timeLabel' : 'Wyprzedzenie $timeLabel';
  }

  String _formatSeconds(int seconds) {
    String two(int v) => v.toString().padLeft(2, '0');
    final s = seconds % 86400;
    final h = s ~/ 3600;
    final m = (s ~/ 60) % 60;
    final sec = s % 60;
    return '${two(h)}:${two(m)}:${two(sec)}';
  }

  void _showTrainDetails(_ActiveTrain train) {
    final run = train.run;
    final last = train.lastConfirmation;
    final typeLabel = run.obiegNumber.obiegType.label;
    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Obieg ${run.obiegNumber}${typeLabel.isNotEmpty ? ' ($typeLabel)' : ''}${run.isNight ? ' 🌙' : ''}',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              if (run.direction != null) ...[
                const SizedBox(height: 4),
                Text(run.direction!, style: const TextStyle(color: Colors.grey)),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(Icons.circle, size: 12, color: _colorForTrain(train)),
                  const SizedBox(width: 8),
                  Text(_labelForTrain(train), style: const TextStyle(fontWeight: FontWeight.w600)),
                ],
              ),
              const SizedBox(height: 8),
              if (last != null)
                Text(
                  'Ostatnie potwierdzenie: ${last.stationName} o ${_formatSeconds(last.actualSeconds)}'
                  '${last.reporterName.isNotEmpty ? ' — zgłosił ${last.reporterName}' : ''}',
                )
              else
                const Text('Brak zgłoszeń od maszynistów — pozycja jest tylko szacowana wg rozkładu.'),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final schedule = context.watch<ScheduleProvider>();
    final trains = _activeTrains;

    return Scaffold(
      appBar: AppBar(title: const Text('Sytuacja ruchowa')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: Row(
              children: schedule.lines.map((line) {
                final selected = line.id == _lineId;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(line.name),
                    selected: selected,
                    onSelected: (_) => _selectLine(line),
                  ),
                );
              }).toList(),
            ),
          ),
          if (_isLoading)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_stations.isEmpty)
            const Expanded(child: Center(child: Text('Brak danych rozkładu dla tej linii')))
          else ...[
            Expanded(child: _buildSchematic(trains)),
            _buildLegend(trains.isEmpty),
          ],
        ],
      ),
    );
  }

  Widget _buildSchematic(List<_ActiveTrain> trains) {
    final width = (_stations.length - 1) * _stationSpacing + 40;
    const height = _topLaneHeight + _trackHeight + _bottomLaneHeight;
    final trackY = _topLaneHeight + 12;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          children: [
            Positioned(
              left: 20,
              right: 20,
              top: trackY,
              child: Container(height: 2, color: Theme.of(context).colorScheme.outlineVariant),
            ),
            for (var i = 0; i < _stations.length; i++) ...[
              Positioned(
                left: 20 + i * _stationSpacing - 5,
                top: trackY - 4,
                child: GestureDetector(
                  onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(_stations[i].name), duration: const Duration(seconds: 2)),
                  ),
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Theme.of(context).colorScheme.surface,
                      border: Border.all(color: Theme.of(context).colorScheme.onSurfaceVariant, width: 1.5),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 20 + i * _stationSpacing - 22,
                top: trackY + 14,
                width: 44,
                child: Text(
                  _stations[i].code,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 10, color: Colors.grey),
                ),
              ),
            ],
            for (final train in trains)
              Positioned(
                left: 20 + train.position * _stationSpacing - 16,
                top: train.movingForward ? trackY - 34 : trackY + 34,
                child: GestureDetector(
                  onTap: () => _showTrainDetails(train),
                  child: Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _colorForTrain(train),
                      boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 3)],
                    ),
                    child: Text(
                      train.run.obiegNumber,
                      style: const TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.clip,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLegend(bool noActiveTrains) {
    Widget dot(Color color, String label) => Padding(
          padding: const EdgeInsets.only(right: 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.circle, size: 10, color: color),
              const SizedBox(width: 4),
              Text(label, style: const TextStyle(fontSize: 11)),
            ],
          ),
        );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            children: [
              dot(Colors.green, 'Punktualnie'),
              dot(Colors.lightBlue, 'Wyprzedzenie'),
              dot(Colors.orange, 'Opóźnienie'),
              dot(Colors.red, 'Duże opóźnienie'),
              dot(Colors.grey, 'Brak zgłoszeń'),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            noActiveTrains
                ? 'Brak kursów w tej chwili na tej linii · odświeżono ${_formatSeconds(_now.hour * 3600 + _now.minute * 60 + _now.second)}'
                : 'Aktualizuje się na żywo · odświeżono ${_formatSeconds(_now.hour * 3600 + _now.minute * 60 + _now.second)}',
            style: const TextStyle(fontSize: 11, color: Colors.grey),
          ),
        ],
      ),
    );
  }
}
