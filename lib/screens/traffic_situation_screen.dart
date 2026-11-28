import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/departure_confirmation_repository.dart';
import '../data/repositories/schedule_repository.dart';
import '../models/capability.dart';
import '../models/day_type.dart';
import '../models/line_closure.dart';
import '../models/metro_line.dart';
import '../models/obieg_type.dart';
import '../models/run_confirmation.dart';
import '../models/station.dart';
import '../models/train_order_swap.dart';
import '../models/train_run.dart';
import '../providers/auth_provider.dart';
import '../providers/schedule_provider.dart';
import '../services/line_closure_sync_service.dart';
import '../services/run_confirmation_sync_service.dart';
import '../services/train_order_swap_sync_service.dart';
import '../utils/station_direction.dart';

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

  /// Czy [deltaSeconds] wynika z jakichkolwiek zgłoszeń (własnych dla tego
  /// kursu albo — w ich braku — z najnowszego zgłoszenia na tej linii), czy
  /// jest to czysta pozycja z rozkładu bez żadnej informacji o opóźnieniu.
  final bool hasDelayInfo;

  /// Numer obiegu, z którym osoba zarządzająca ruchem ręcznie zamieniła
  /// pozycję tego kursu (patrz [TrainOrderSwap]) — null, gdy bez zmian.
  final String? swappedWithObieg;

  /// True, gdy [lastConfirmation] istnieje, ale maszynista nie potwierdził
  /// kolejnego przystanku na czas — pokazywana pozycja/opóźnienie NIE
  /// pochodzi już z tego zgłoszenia, tylko wróciła do stanu regulowanego
  /// przez system (na podstawie innych pociągów na linii).
  final bool isStaleConfirmation;

  _ActiveTrain({
    required this.run,
    required this.position,
    required this.deltaSeconds,
    required this.movingForward,
    required this.lastConfirmation,
    required this.hasDelayInfo,
    this.swappedWithObieg,
    this.isStaleConfirmation = false,
  });

  bool get hasLiveConfirmation => lastConfirmation != null;
}

class _TrafficSituationScreenState extends State<TrafficSituationScreen> {
  static const _stationSpacing = 64.0;
  static const _stationSquareSize = 14.0;
  static const _trainSquareSize = 30.0;
  // Odstęp między dwoma torami — mieści etykiety kodów stacji pośrodku.
  static const _trackGap = 64.0;

  final _scheduleRepository = ScheduleRepository();
  final _syncService = RunConfirmationSyncService();
  final _swapSyncService = TrainOrderSwapSyncService();
  final _closureSync = LineClosureSyncService();

  int? _lineId;
  String? _lineName;
  List<Station> _stations = [];
  List<TrainRun> _candidateRuns = [];
  List<RunConfirmation> _confirmations = [];
  List<TrainOrderSwap> _swaps = [];
  List<LineClosure> _closures = [];
  bool _isLoading = false;
  Timer? _tickTimer;
  StreamSubscription<List<RunConfirmation>>? _confirmationsSub;
  StreamSubscription<List<TrainOrderSwap>>? _swapsSub;
  StreamSubscription<List<LineClosure>>? _closuresSub;
  DateTime _now = DateTime.now();

  /// Klucz doby rozkładowej, pod którym założono bieżące subskrypcje
  /// zgłoszeń/zamian — do wykrycia zmiany doby w tickerze (patrz initState).
  String? _subscribedDateKey;

  /// Numer obiegu wybranego jako pierwszy do zamiany kolejności — czekamy na
  /// wskazanie drugiego pociągu na schemacie, żeby dokończyć zamianę.
  String? _swapSourceObieg;

  /// Przesunięcie zegara ustawione przez administratora do testowania ruchu
  /// o dowolnej porze — [_simulatedNow] dalej płynie w czasie rzeczywistym,
  /// tylko przesunięte o tę wartość, więc pociągi nadal poruszają się "na
  /// żywo" względem symulowanej godziny.
  Duration _simulatedOffset = Duration.zero;
  bool get _isSimulatingTime => _simulatedOffset != Duration.zero;
  DateTime get _simulatedNow => DateTime.now().add(_simulatedOffset);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
    _tickTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted) return;
      setState(() => _now = _simulatedNow);
      // Subskrypcje zgłoszeń i lista kursów są przypięte do doby
      // rozkładowej z chwili wyboru linii. Ekran bywa otwarty na stałe
      // (dyspozytor), więc gdy o 3:00 zaczyna się nowa doba, trzeba je
      // założyć na nowo — inaczej do końca dnia nasłuchiwałby wczorajszego
      // klucza i pokazywał pociągi "czysto rozkładowo", bez żadnego sygnału,
      // że zgłoszenia maszynistów już do niego nie docierają.
      final subscribedKey = _subscribedDateKey;
      if (subscribedKey != null &&
          !_isLoading &&
          subscribedKey != DepartureConfirmationRepository.todayKey()) {
        final lineId = _lineId;
        final lines = context.read<ScheduleProvider>().lines.where((l) => l.id == lineId);
        if (lines.isNotEmpty) unawaited(_selectLine(lines.first));
      }
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _confirmationsSub?.cancel();
    _swapsSub?.cancel();
    _closuresSub?.cancel();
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
      _lineName = line.name;
      _isLoading = true;
      _swapSourceObieg = null;
    });
    // Sortujemy po numerze z kodu stacji (A1..A23, C1..C21...), a nie po
    // `sequence` z bazy — tak najniższy numer zawsze wypada po lewej, a
    // najwyższy po prawej, niezależnie od tego, w którą stronę biegnie
    // numeracja `sequence` w bazie. Dolny tor schematu to kierunek rosnących
    // numerów (np. A1 -> A23), górny to malejących.
    final stations = await _scheduleRepository.getStations(line.id!);
    stations.sort((a, b) => stationCodeNumber(a.code).compareTo(stationCodeNumber(b.code)));
    final runs = await _loadCandidateRuns(line.id!);
    if (!mounted) return;
    setState(() {
      _stations = stations;
      _candidateRuns = runs;
      _isLoading = false;
    });

    // Jeden klucz dla obu subskrypcji i do porównania w tickerze (patrz
    // initState) — liczony raz, żeby zmiana doby między tymi dwiema liniami
    // nie rozjechała zgłoszeń i zamian na dwie różne daty.
    final dateKey = DepartureConfirmationRepository.todayKey();
    _subscribedDateKey = dateKey;

    await _confirmationsSub?.cancel();
    _confirmationsSub = _syncService
        .watchToday(line: line.name, confirmationDate: dateKey)
        .listen((confirmations) {
      if (!mounted) return;
      setState(() => _confirmations = confirmations);
    }, onError: (_) {});

    await _swapsSub?.cancel();
    _swapsSub = _swapSyncService
        .watchToday(line: line.name, confirmationDate: dateKey)
        .listen((swaps) {
      if (!mounted) return;
      setState(() => _swaps = swaps);
    }, onError: (_) {});

    await _closuresSub?.cancel();
    _closuresSub = _closureSync.watchActiveForLine(line.name).listen((
      closures,
    ) {
      if (!mounted) return;
      setState(() => _closures = closures);
    }, onError: (_) {});
  }

  /// Ładuje kursy DOBY ROZKŁADOWEJ (patrz DayTypeCode.fromServiceDay): przed
  /// 3:00 to wciąż wczorajszy typ dnia, bo tylko jego kursy nocne jeżdżą, a
  /// pierwsze kursy nowego typu startują ok. 4:00 — dokładnie tak, jak liczy
  /// to zegar punktualności i start zmiany. Dwa wcześniejsze błędy brały się
  /// z mieszania typów: okno "wczorajszy typ tylko do 1:00" gubiło kursy
  /// nocne między 1:00 a 3:00 (ekran mówił "brak kursów", gdy jechało
  /// kilkanaście składów), a dokładanie DZISIEJSZEGO typu po północy
  /// sprawiało, że kurs jutrzejszej nocy (np. sobota 23:55→00:25) pasował do
  /// `rawNow + 86400` w _computeActiveTrain, uchodził za jadący teraz i
  /// wygrywał deduplikację po numerze obiegu z prawdziwym kursem piątkowym.
  Future<List<TrainRun>> _loadCandidateRuns(int lineId) async {
    final serviceType = DayTypeCode.fromServiceDay(_simulatedNow);
    return _scheduleRepository.getAllRunsForDay(lineId, serviceType.code);
  }

  List<_ActiveTrain> get _activeTrains {
    if (_stations.isEmpty) return [];
    final stationIndex = {for (var i = 0; i < _stations.length; i++) _stations[i].code: i};

    final confirmationsByRun = <String, List<RunConfirmation>>{};
    RunConfirmation? mostRecentOnLine;
    for (final c in _confirmations) {
      final key = '${c.dayType}|${c.obiegNumber}|${c.isNight}|${c.runStartSeconds}';
      confirmationsByRun.putIfAbsent(key, () => []).add(c);
      if (mostRecentOnLine == null || c.actualSeconds > mostRecentOnLine.actualSeconds) {
        mostRecentOnLine = c;
      }
    }
    // Pociągi na tej samej linii jadą jeden za drugim w stałej kolejności i
    // nie mogą się wyprzedzać — jeśli najnowsze zgłoszenie z linii pokazuje
    // opóźnienie/wyprzedzenie, przyjmujemy je jako domyślne dla kursów, które
    // nie mają jeszcze własnego zgłoszenia, zamiast zakładać, że jadą
    // idealnie na czas.
    final fallbackDelta = mostRecentOnLine?.deltaSeconds;

    // Ten sam obieg nie może fizycznie jechać w dwóch miejscach naraz —
    // zostawiamy tylko jednego kandydata na obieg, preferując kurs z
    // własnym, bezpośrednim zgłoszeniem nad czystym oszacowaniem.
    final byObieg = <String, _ActiveTrain>{};
    for (final run in _candidateRuns) {
      if (run.startSeconds == null) continue;
      final key = '${run.dayType}|${run.obiegNumber}|${run.isNight}|${run.startSeconds}';
      final active = _computeActiveTrain(
        run,
        stationIndex,
        confirmationsByRun[key] ?? const [],
        fallbackDelta,
      );
      if (active == null) continue;
      final existing = byObieg[run.obiegNumber];
      if (existing == null || (active.hasLiveConfirmation && !existing.hasLiveConfirmation)) {
        byObieg[run.obiegNumber] = active;
      }
    }

    // Ręczne zamiany kolejności (uprawnienie manageTraffic) — wymieniamy całą
    // wyliczoną pozycję/status między dwoma obiegami, zostawiając każdemu
    // tylko jego własną tożsamość (numer obiegu, typ, kierunek z [TrainRun]).
    for (final swap in _swaps) {
      final a = byObieg[swap.obiegA];
      final b = byObieg[swap.obiegB];
      if (a == null || b == null) continue;
      byObieg[swap.obiegA] = _ActiveTrain(
        run: a.run,
        position: b.position,
        deltaSeconds: b.deltaSeconds,
        movingForward: b.movingForward,
        lastConfirmation: b.lastConfirmation,
        hasDelayInfo: b.hasDelayInfo,
        swappedWithObieg: swap.obiegB,
        isStaleConfirmation: b.isStaleConfirmation,
      );
      byObieg[swap.obiegB] = _ActiveTrain(
        run: b.run,
        position: a.position,
        deltaSeconds: a.deltaSeconds,
        movingForward: a.movingForward,
        lastConfirmation: a.lastConfirmation,
        hasDelayInfo: a.hasDelayInfo,
        swappedWithObieg: swap.obiegA,
        isStaleConfirmation: a.isStaleConfirmation,
      );
    }

    return byObieg.values.toList();
  }

  /// Ile przystanków bez nowego zgłoszenia tolerujemy, zanim uznamy własne
  /// zgłoszenie kursu za nieaktualne (maszynista przestał potwierdzać kolejne
  /// odjazdy) i wrócimy do pozycji regulowanej przez system.
  static const _staleAfterStops = 1;

  /// Wyznacza aktualną pozycję kursu na linii, jeśli w tej chwili jedzie.
  /// Sekundy przystanków są normalizowane tak, by rosły monotonicznie nawet
  /// gdy kurs przechodzi przez północ (np. 23:50 -> 00:05 w rozkładzie to
  /// surowo 85800 -> 300; po normalizacji: 85800 -> 86700).
  _ActiveTrain? _computeActiveTrain(
    TrainRun run,
    Map<String, int> stationIndex,
    List<RunConfirmation> confirmations,
    int? fallbackDelta,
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

    final rawNow = _now.hour * 3600 + _now.minute * 60 + _now.second;

    ({double position, bool movingForward, int segSequence})? locate(int delta) {
      final estimated = normalized.map((s) => s + delta).toList();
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

      return (
        position: idxA + (idxB - idxA) * frac,
        movingForward: idxB >= idxA,
        segSequence: stops[segIndex].sequence,
      );
    }

    if (last != null) {
      final own = locate(last.deltaSeconds);
      if (own != null && own.segSequence - last.stopSequence <= _staleAfterStops) {
        return _ActiveTrain(
          run: run,
          position: own.position,
          deltaSeconds: last.deltaSeconds,
          movingForward: own.movingForward,
          lastConfirmation: last,
          hasDelayInfo: true,
        );
      }
    }

    // Brak własnego zgłoszenia albo jest już nieaktualne (maszynista
    // przestał potwierdzać kolejne przystanki) — wracamy do stanu
    // zasadniczego, regulowanego na podstawie innych pociągów na linii.
    final delta = fallbackDelta ?? 0;
    final fallback = locate(delta);
    if (fallback == null) return null;
    return _ActiveTrain(
      run: run,
      position: fallback.position,
      deltaSeconds: delta,
      movingForward: fallback.movingForward,
      lastConfirmation: last,
      hasDelayInfo: fallbackDelta != null,
      isStaleConfirmation: last != null,
    );
  }

  Color _colorForTrain(_ActiveTrain train) {
    if (!train.hasDelayInfo) return Colors.grey;
    final absDelta = train.deltaSeconds.abs();
    if (absDelta <= 30) return Colors.green;
    if (train.deltaSeconds < 0) return Colors.lightBlue;
    if (absDelta <= 300) return Colors.orange;
    return Colors.red;
  }

  String _labelForTrain(_ActiveTrain train) {
    if (!train.hasDelayInfo) return 'Szacowane wg rozkładu';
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

  // Zamiana kolejności to decyzja ruchowa (w rzeczywistości dyspozytora),
  // więc pytamy o uprawnienie do zarządzania ruchem, a nie o stanowisko.
  bool get _canReorderTrains =>
      context.read<AuthProvider>().appUser?.can(Capability.manageTraffic) ?? false;

  // Reset sytuacji ruchowej i symulacja godziny to narzędzia utrzymania
  // aplikacji (kasowanie cudzych potwierdzeń, testy), nie praca ruchowa —
  // zostają przy technicznej fladze administratora, niezależnej od stanowiska.
  bool get _isAdmin => context.read<AuthProvider>().appUser?.isAdmin ?? false;

  String _formatDate(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)}.${d.year}';
  }

  Future<void> _reloadCandidateRunsForSimulatedTime() async {
    final lineId = _lineId;
    if (lineId == null) return;
    final runs = await _loadCandidateRuns(lineId);
    if (mounted) setState(() => _candidateRuns = runs);
  }

  void _stopTimeSimulation() {
    setState(() {
      _simulatedOffset = Duration.zero;
      _now = _simulatedNow;
    });
    _reloadCandidateRunsForSimulatedTime();
  }

  Future<void> _openTimeSimulationMenu() async {
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Symulacja czasu'),
        children: [
          if (_isSimulatingTime)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
              child: Text(
                'Aktywna: ${_formatDate(_simulatedNow)} '
                '${_formatSeconds(_simulatedNow.hour * 3600 + _simulatedNow.minute * 60 + _simulatedNow.second)}',
                style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.w600),
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext, 'set'),
            child: const Row(
              children: [
                Icon(Icons.edit_calendar, size: 18),
                SizedBox(width: 10),
                Text('Ustaw symulowaną godzinę'),
              ],
            ),
          ),
          if (_isSimulatingTime)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, 'stop'),
              child: const Row(
                children: [
                  Icon(Icons.restore, size: 18),
                  SizedBox(width: 10),
                  Text('Wróć do czasu rzeczywistego'),
                ],
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Anuluj'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'set') {
      await _showTimeSimulationPickers();
    } else if (action == 'stop') {
      _stopTimeSimulation();
    }
  }

  Future<void> _showTimeSimulationPickers() async {
    final base = _simulatedNow;
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: base,
      firstDate: DateTime.now().subtract(const Duration(days: 2)),
      lastDate: DateTime.now().add(const Duration(days: 3)),
      helpText: 'Symulowana data',
      cancelText: 'Anuluj',
      confirmText: 'Dalej',
    );
    if (pickedDate == null || !mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(base),
      helpText: 'Symulowana godzina',
    );
    if (pickedTime == null || !mounted) return;

    final target = DateTime(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
      pickedTime.hour,
      pickedTime.minute,
    );
    setState(() {
      _simulatedOffset = target.difference(DateTime.now());
      _now = _simulatedNow;
    });
    await _reloadCandidateRunsForSimulatedTime();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Symulacja czasu włączona: ${_formatDate(_now)} '
          '${_formatSeconds(_now.hour * 3600 + _now.minute * 60 + _now.second)}',
        ),
      ),
    );
  }

  Future<void> _confirmReset() async {
    final lineName = _lineName;
    if (lineName == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Resetuj sytuację ruchową'),
        content: Text(
          'Usunie wszystkie dzisiejsze zgłoszenia odjazdów i ręczne zamiany kolejności '
          'dla linii $lineName. Pozycje pociągów wrócą do czystego rozkładu i zaktualizują '
          'się dopiero po kolejnym potwierdzeniu odjazdu przez maszynistę.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Anuluj')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Resetuj'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final today = DepartureConfirmationRepository.todayKey();
      await Future.wait([
        _syncService.clearForLine(line: lineName, confirmationDate: today),
        _swapSyncService.clearForLine(line: lineName, confirmationDate: today),
      ]);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Zresetowano sytuację ruchową dla linii $lineName')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nie udało się zresetować sytuacji ruchowej')),
      );
    }
  }

  void _showTrainDetails(_ActiveTrain train) {
    final run = train.run;
    final last = train.lastConfirmation;
    final typeLabel = run.obiegNumber.obiegType.label;
    final canReorder = _canReorderTrains;
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => SafeArea(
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
              if (last != null) ...[
                Text(
                  'Ostatnie potwierdzenie: ${last.stationName} o ${_formatSeconds(last.actualSeconds)}'
                  '${last.reporterName.isNotEmpty ? ' — zgłosił ${last.reporterName}' : ''}',
                ),
                if (train.isStaleConfirmation) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'Maszynista nie potwierdził kolejnego przystanku, więc pozycja '
                    'wróciła do stanu regulowanego przez system (na podstawie innych '
                    'pociągów na linii).',
                    style: TextStyle(color: Colors.grey),
                  ),
                ],
              ]
              else if (train.hasDelayInfo)
                const Text(
                  'Brak własnego zgłoszenia dla tego kursu — przyjęto opóźnienie '
                  'z najnowszego zgłoszenia na tej linii (pociągi jadą jeden za drugim '
                  'i nie mogą się wyprzedzać).',
                )
              else
                const Text('Brak zgłoszeń od maszynistów — pozycja jest tylko szacowana wg rozkładu.'),
              if (train.swappedWithObieg != null) ...[
                const SizedBox(height: 8),
                Text(
                  'Kolejność ręcznie zamieniona z obiegiem ${train.swappedWithObieg}.',
                  style: const TextStyle(fontStyle: FontStyle.italic, color: Colors.grey),
                ),
              ],
              if (canReorder) ...[
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.pop(sheetContext);
                    _startSwapSelection(run.obiegNumber);
                  },
                  icon: const Icon(Icons.swap_horiz),
                  label: const Text('Zamień kolejność z innym pociągiem'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _startSwapSelection(String obiegNumber) {
    setState(() => _swapSourceObieg = obiegNumber);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Wybierz drugi pociąg na schemacie, żeby zamienić kolejność z obiegiem $obiegNumber'),
        action: SnackBarAction(label: 'Anuluj', onPressed: () => setState(() => _swapSourceObieg = null)),
        duration: const Duration(seconds: 8),
      ),
    );
  }

  Future<void> _completeSwap(String targetObieg) async {
    final source = _swapSourceObieg;
    final lineName = _lineName;
    if (source == null || lineName == null) return;
    setState(() => _swapSourceObieg = null);
    if (source == targetObieg) return;

    final appUser = context.read<AuthProvider>().appUser;
    if (appUser == null) return;
    try {
      await _swapSyncService.toggle(
        line: lineName,
        confirmationDate: DepartureConfirmationRepository.todayKey(),
        obiegA: source,
        obiegB: targetObieg,
        reporterId: appUser.uid,
        reporterName: appUser.hasProfileData ? appUser.displayName : appUser.email,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Zamieniono kolejność: obieg $source ↔ obieg $targetObieg')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nie udało się zapisać zamiany kolejności')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final schedule = context.watch<ScheduleProvider>();
    final trains = _activeTrains;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Sytuacja ruchowa'),
        actions: [
          if (_isAdmin)
            IconButton(
              icon: Icon(
                _isSimulatingTime ? Icons.schedule : Icons.schedule_outlined,
                color: _isSimulatingTime ? Colors.orange : null,
              ),
              tooltip: _isSimulatingTime
                  ? 'Symulacja czasu aktywna — zmień lub wyłącz'
                  : 'Symuluj godzinę (test ruchu pociągów)',
              onPressed: _openTimeSimulationMenu,
            ),
          if (_isAdmin && _lineName != null)
            IconButton(
              icon: const Icon(Icons.restart_alt),
              tooltip: 'Resetuj sytuację ruchową',
              onPressed: _confirmReset,
            ),
        ],
      ),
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
          if (_swapSourceObieg != null)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Wybierz drugi pociąg, żeby zamienić kolejność z obiegiem $_swapSourceObieg'),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _swapSourceObieg = null),
                    child: const Text('Anuluj'),
                  ),
                ],
              ),
            ),
          if (_isSimulatingTime)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.schedule, size: 16, color: Colors.orange),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Symulacja czasu: ${_formatDate(_now)} '
                      '${_formatSeconds(_now.hour * 3600 + _now.minute * 60 + _now.second)}',
                      style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.w600, fontSize: 12),
                    ),
                  ),
                  TextButton(onPressed: _stopTimeSimulation, child: const Text('Wyłącz')),
                ],
              ),
            ),
          if (_isLoading)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_stations.isEmpty)
            const Expanded(child: Center(child: Text('Brak danych rozkładu dla tej linii')))
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                'Górny tor: ${_stations.last.code} → ${_stations.first.code} · '
                'Dolny tor: ${_stations.first.code} → ${_stations.last.code}',
                style: const TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
            Expanded(child: _buildSchematic(trains)),
            _buildLegend(trains.isEmpty),
          ],
        ],
      ),
    );
  }

  // Schemat dwutorowy: górny tor to kierunek malejących numerów stacji
  // (np. A23 -> A1), dolny to kierunek rosnących (A1 -> A23) — tak jak na
  // prawdziwej tablicy dyspozytorskiej. Stacje po lewej mają najniższy
  // numer, po prawej najwyższy (patrz sortowanie w [_selectLine]).
  //
  // Gdy cały schemat nie mieści się w szerokości ekranu, dzielimy go na kilka
  // "wierszy" ustawionych jeden pod drugim (jak zawijanie tekstu w Excelu) —
  // patrz [_splitStationsIntoRows].
  Widget _buildSchematic(List<_ActiveTrain> trains) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final rows = _splitStationsIntoRows(constraints.maxWidth);
        if (rows.length <= 1) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: _buildSchematicRow(
              rows.isNotEmpty ? rows.first : List.generate(_stations.length, (i) => i),
              trains,
              isLastRow: true,
            ),
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                _buildSchematicRow(rows[i], trains, isLastRow: i == rows.length - 1),
              ],
            ],
          ),
        );
      },
    );
  }

  /// Dzieli listę stacji na wiersze mieszczące się w [availableWidth] —
  /// każdy wiersz zaczyna się od ostatniej stacji poprzedniego (dzielimy
  /// dokładnie na granicy dwóch stacji, nigdy w środku stacji), dzięki czemu
  /// żaden odcinek toru między dwiema sąsiednimi stacjami nie "znika"
  /// między wierszami — pociąg jadący przez taką granicę zawsze mieści się
  /// w którymś z nich.
  List<List<int>> _splitStationsIntoRows(double availableWidth) {
    final n = _stations.length;
    if (n <= 2) return n == 0 ? [] : [List.generate(n, (i) => i)];

    final maxByWidth = ((availableWidth - 40) / _stationSpacing).floor() + 1;
    final capacity = maxByWidth.clamp(2, n);
    if (capacity >= n) return [List.generate(n, (i) => i)];

    final rows = <List<int>>[];
    var start = 0;
    while (start < n - 1) {
      final end = (start + capacity - 1).clamp(0, n - 1);
      rows.add(List.generate(end - start + 1, (i) => start + i));
      if (end >= n - 1) break;
      start = end;
    }
    return rows;
  }

  Widget _buildSchematicRow(List<int> stationIndices, List<_ActiveTrain> trains, {required bool isLastRow}) {
    final lo = stationIndices.first;
    final hi = stationIndices.last;
    final rowTrains = trains.where((t) {
      if (isLastRow) return t.position >= lo && t.position <= hi;
      return t.position >= lo && t.position < hi;
    });

    final width = (stationIndices.length - 1) * _stationSpacing + 40;
    const topTrackY = _trainSquareSize;
    const bottomTrackY = topTrackY + _trackGap;
    const height = bottomTrackY + _trainSquareSize;
    final outline = Theme.of(context).colorScheme.outlineVariant;
    final onSurfaceVariant = Theme.of(context).colorScheme.onSurfaceVariant;
    final surface = Theme.of(context).colorScheme.surface;

    Widget stationSquare() => Container(
          width: _stationSquareSize,
          height: _stationSquareSize,
          decoration: BoxDecoration(
            color: surface,
            border: Border.all(color: onSurfaceVariant, width: 1.5),
            borderRadius: BorderRadius.circular(3),
          ),
        );

    // Zamknięte odcinki (patrz LineClosure) — czerwony pasek NAD podstawowym
    // torem, tylko dla tej części zamknięcia, która mieści się w TYM
    // wierszu (przy podziale na wiele wierszy każdy rysuje tylko swoją
    // część, patrz _splitStationsIntoRows). Blokuje OBA kierunki, więc pasek
    // na obu torach.
    final closureBars = <Widget>[];
    for (final closure in _closures) {
      final fromIdx = _stations.indexWhere((s) => s.code == closure.fromStationCode);
      final toIdx = _stations.indexWhere((s) => s.code == closure.toStationCode);
      if (fromIdx == -1 || toIdx == -1) continue;
      final closureLo = fromIdx < toIdx ? fromIdx : toIdx;
      final closureHi = fromIdx < toIdx ? toIdx : fromIdx;
      final overlapLo = closureLo > lo ? closureLo : lo;
      final overlapHi = closureHi < hi ? closureHi : hi;
      if (overlapLo >= overlapHi) continue;
      final left = 20 + (overlapLo - lo) * _stationSpacing;
      final barWidth = (overlapHi - overlapLo) * _stationSpacing;
      for (final trackY in [topTrackY, bottomTrackY]) {
        closureBars.add(
          Positioned(
            left: left,
            top: trackY - 1,
            width: barWidth,
            child: Container(height: 4, color: Colors.red),
          ),
        );
      }
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          children: [
            Positioned(
              left: 20,
              right: 20,
              top: topTrackY,
              child: Container(height: 2, color: outline),
            ),
            Positioned(
              left: 20,
              right: 20,
              top: bottomTrackY,
              child: Container(height: 2, color: outline),
            ),
            ...closureBars,
            for (var local = 0; local < stationIndices.length; local++) ...[
              Positioned(
                left: 20 + local * _stationSpacing - _stationSquareSize / 2,
                top: topTrackY - _stationSquareSize / 2,
                child: stationSquare(),
              ),
              Positioned(
                left: 20 + local * _stationSpacing - _stationSquareSize / 2,
                top: bottomTrackY - _stationSquareSize / 2,
                child: stationSquare(),
              ),
              Positioned(
                left: 20 + local * _stationSpacing - 22,
                top: topTrackY + (_trackGap - 14) / 2,
                width: 44,
                child: GestureDetector(
                  onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(_stations[stationIndices[local]].name),
                      duration: const Duration(seconds: 2),
                    ),
                  ),
                  child: Text(
                    _stations[stationIndices[local]].code,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.grey),
                  ),
                ),
              ),
            ],
            for (final train in rowTrains)
              Positioned(
                left: 20 + (train.position - lo) * _stationSpacing - _trainSquareSize / 2,
                top: (train.movingForward ? bottomTrackY : topTrackY) - _trainSquareSize / 2,
                child: GestureDetector(
                  onTap: () {
                    if (_swapSourceObieg != null) {
                      _completeSwap(train.run.obiegNumber);
                    } else {
                      _showTrainDetails(train);
                    }
                  },
                  child: Container(
                    width: _trainSquareSize,
                    height: _trainSquareSize,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(7),
                      color: _colorForTrain(train),
                      boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 3)],
                      border: train.run.obiegNumber == _swapSourceObieg
                          ? Border.all(color: Colors.white, width: 3)
                          : null,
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
