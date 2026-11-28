import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/metro_geometry_repository.dart';
import '../models/metro_line_geometry.dart';
import '../providers/auth_provider.dart';
import '../services/compass_service.dart';
import '../services/motion_settings_service.dart';
import '../services/speed_estimation_service.dart';
import '../utils/line_bearing_profile.dart';

/// Referencyjna geometria tras M1/M2 (kształt trasy, nie linia prosta między
/// stacjami) plus łącznik Z1 i poglądowy schemat STP Kabaty — wyprowadzone
/// z publicznego feedu GTFS ZTM Warszawa i publicznie dostępnych opisów.
/// Czysto materiał referencyjny do przeglądania, bez edycji.
class MetroGeometryMapScreen extends StatefulWidget {
  const MetroGeometryMapScreen({super.key});

  @override
  State<MetroGeometryMapScreen> createState() => _MetroGeometryMapScreenState();
}

class _ProjectedLine {
  final String line;
  final List<Offset> shape;
  final List<({String name, Offset pos, double distKm})> stations;

  _ProjectedLine({required this.line, required this.shape, required this.stations});
}

class _MetroGeometryMapScreenState extends State<MetroGeometryMapScreen> {
  final _repository = MetroGeometryRepository();
  final _transformController = TransformationController();
  bool _fittedToView = false;

  bool _loading = true;
  _ProjectedLine? _m1;
  _ProjectedLine? _m2;
  Offset? _z1From;
  Offset? _z1To;
  Size _canvasSize = const Size(1200, 1800);

  ({String line, String name, double distKm})? _selectedStation;

  // Test pozycjonowania "na oko" (dead reckoning) — wyłącznie dla admina,
  // patrz _buildDeadReckoningTestPanel. Osobna instancja usługi, nie ta sama
  // co realna jazda: ten ekran nie ma kontekstu służby, to samodzielne,
  // doraźne narzędzie diagnostyczne, uruchamialne niezależnie od tego, czy
  // trwa jakakolwiek zmiana.
  final _testSpeedService = SpeedEstimationService();
  final _motionSettings = MotionSettingsService();
  String? _testLine;
  ({String name, Offset pos, double distKm})? _testStartStation;
  bool _testDirectionForward = true;
  bool _testRunning = false;
  DateTime? _testStartedAt;
  // Odświeża sam wyświetlany czas trwania testu — ValueListenableBuilder na
  // dystansie sam w sobie NIE wystarczy: gdy telefon leży bez ruchu (albo
  // próbki spadają poniżej progu szumu), dystans się nie zmienia, notifier
  // nie powiadamia, a licznik czasu zamarłby razem z nim, mimo że test wciąż
  // trwa.
  Timer? _testTicker;

  // Korekta pozycji z dopasowania łuków kompasu (patrz _handleCurveDetected)
  // — dodawana do surowego dystansu z akcelerometru przed wyznaczeniem
  // pozycji na mapie. Osobna instancja usługi od reszty testu, tak samo jak
  // _testSpeedService (patrz komentarz przy nim) — to samodzielne narzędzie
  // diagnostyczne, nie prawdziwa jazda.
  final _compassService = CompassService();
  // Urządzenie bez magnetometru (tablety Galaxy Tab A mają sam akcelerometr)
  // — pokazujemy to wprost zamiast wiecznego "brak odczytu".
  bool _compassUnavailable = false;
  LineBearingProfile? _m1BearingProfile;
  LineBearingProfile? _m2BearingProfile;
  double _testCorrectionMeters = 0;
  double? _lastCurveObservedDeg;
  double? _lastCurveMatchedDistanceM;
  bool _lastCurveMatched = false;

  @override
  void dispose() {
    _transformController.dispose();
    _testSpeedService.dispose();
    _compassService.dispose();
    _testTicker?.cancel();
    super.dispose();
  }

  /// Domyślny widok InteractiveViewer pokazuje płótno 1:1 od lewego górnego
  /// rogu — bez tego maszynista widziałby tylko wąski fragment mapy przy
  /// otwarciu ekranu i musiałby ręcznie oddalać, żeby zobaczyć całość.
  /// Woła się raz, dopiero gdy znamy realny rozmiar widocznego obszaru
  /// (LayoutBuilder) i rozmiar płótna (po wczytaniu geometrii).
  void _fitToView(Size viewportSize) {
    if (_fittedToView || _loading) return;
    _fittedToView = true;
    final scale = min(
      viewportSize.width / _canvasSize.width,
      viewportSize.height / _canvasSize.height,
    ).clamp(0.2, 1.0);
    final dx = (viewportSize.width - _canvasSize.width * scale) / 2;
    final dy = (viewportSize.height - _canvasSize.height * scale) / 2;
    _transformController.value = Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, scale, 1);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final m1Geo = await _repository.getLine('m1');
    final m2Geo = await _repository.getLine('m2');
    final z1 = await _repository.getZ1Connector();

    // Profil namiaru toru (dla dopasowania łuków kompasu, patrz
    // _handleCurveDetected) — liczony raz tutaj z prawdziwych lat/lon, NIE z
    // rzutu do rysowania mapy niżej (ten jest tylko poglądowy dla ekranu).
    _m1BearingProfile = buildLineBearingProfile(m1Geo);
    _m2BearingProfile = buildLineBearingProfile(m2Geo);

    // Rzut równoodległościowy skorygowany o cos(szer. geogr.) — Warszawa jest
    // na tyle mała, że nie potrzeba nic dokładniejszego. Skala dobierana
    // dynamicznie z realnych granic danych, żeby nie zależeć od stałych
    // dopasowanych ręcznie do obecnego przebiegu tras.
    final allPoints = [...m1Geo.shape, ...m2Geo.shape];
    final meanLat = allPoints.map((p) => p.lat).reduce((a, b) => a + b) / allPoints.length;
    final cosLat = cos(meanLat * pi / 180);
    const metersPerDegreeLat = 111320.0;

    Offset projectLatLon(double lat, double lon) => Offset(
          lon * cosLat * metersPerDegreeLat,
          -lat * metersPerDegreeLat,
        );

    final m1Shape = m1Geo.shape.map((p) => projectLatLon(p.lat, p.lon)).toList();
    final m2Shape = m2Geo.shape.map((p) => projectLatLon(p.lat, p.lon)).toList();
    final allProjected = [...m1Shape, ...m2Shape];

    final minX = allProjected.map((p) => p.dx).reduce(min);
    final maxX = allProjected.map((p) => p.dx).reduce(max);
    final minY = allProjected.map((p) => p.dy).reduce(min);
    final maxY = allProjected.map((p) => p.dy).reduce(max);

    const targetWidth = 1200.0;
    const pad = 90.0;
    final pxPerMeter = (targetWidth - 2 * pad) / (maxX - minX);

    Offset toCanvas(Offset meters) => Offset(
          (meters.dx - minX) * pxPerMeter + pad,
          (meters.dy - minY) * pxPerMeter + pad,
        );

    _ProjectedLine buildLine(String line, List<Offset> shapeMeters, MetroLineGeometry geo) =>
        _ProjectedLine(
          line: line,
          shape: shapeMeters.map(toCanvas).toList(),
          stations: geo.stations
              .map(
                (s) => (
                  name: s.name,
                  pos: toCanvas(projectLatLon(s.lat, s.lon)),
                  distKm: s.distKm,
                ),
              )
              .toList(),
        );

    _m1 = buildLine('m1', m1Shape, m1Geo);
    _m2 = buildLine('m2', m2Shape, m2Geo);

    final z1FromLine = z1.fromLine == 'm1' ? m1Geo : m2Geo;
    final z1ToLine = z1.toLine == 'm1' ? m1Geo : m2Geo;
    final z1FromStation = z1FromLine.stations.firstWhere((s) => s.name == z1.fromStation);
    final z1ToStation = z1ToLine.stations.firstWhere((s) => s.name == z1.toStation);
    _z1From = toCanvas(projectLatLon(z1FromStation.lat, z1FromStation.lon));
    _z1To = toCanvas(projectLatLon(z1ToStation.lat, z1ToStation.lon));

    _canvasSize = Size(
      (maxX - minX) * pxPerMeter + 2 * pad,
      (maxY - minY) * pxPerMeter + 2 * pad,
    );

    if (mounted) setState(() => _loading = false);
  }

  ({double totalKm, int stationCount, double shortestM, double longestM}) _stats(_ProjectedLine line) {
    final distances = line.stations.map((s) => s.distKm).toList();
    var shortest = double.infinity;
    var longest = 0.0;
    for (var i = 1; i < distances.length; i++) {
      final leg = (distances[i] - distances[i - 1]) * 1000;
      shortest = min(shortest, leg);
      longest = max(longest, leg);
    }
    return (
      totalKm: distances.last,
      stationCount: line.stations.length,
      shortestM: shortest,
      longestM: longest,
    );
  }

  Future<void> _startTest() async {
    if (_testLine == null || _testStartStation == null) return;
    final axis = await _motionSettings.getAxis();
    final axisInverted = await _motionSettings.getAxisInverted();
    if (!mounted) return;
    _testSpeedService.start(axis: axis, axisInverted: axisInverted);
    _testSpeedService.resetVelocity();
    _compassService.start(
      onCurveDetected: _handleCurveDetected,
      onUnavailable: () {
        if (mounted) setState(() => _compassUnavailable = true);
      },
    );
    _testTicker?.cancel();
    _testTicker = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    setState(() {
      _testRunning = true;
      _compassUnavailable = false;
      _testStartedAt = DateTime.now();
      _testCorrectionMeters = 0;
      _lastCurveObservedDeg = null;
      _lastCurveMatchedDistanceM = null;
      _lastCurveMatched = false;
    });
  }

  void _stopTest() {
    _testSpeedService.stop();
    _compassService.stop();
    _testTicker?.cancel();
    _testTicker = null;
    setState(() => _testRunning = false);
  }

  /// Wywoływane przez [CompassService] po wykryciu wyraźnego, sumarycznego
  /// skrętu — próbuje dopasować go (map-matching) do konkretnego miejsca na
  /// trasie w oknie wokół aktualnie szacowanej pozycji, i jeśli się uda,
  /// koryguje [_testCorrectionMeters] tak, żeby znacznik na mapie "przeskoczył"
  /// dokładnie tam, gdzie geometria mówi, że ten łuk się kończy.
  ///
  /// Znak [observedDeltaDeg] z kompasu NIE jest skalibrowany (podobnie jak
  /// oś przyspieszenia w SpeedEstimationService — zależy od zamontowania
  /// telefonu) — próbujemy dopasowania z obu znakami i bierzemy ten, który
  /// się w ogóle zmieści w tolerancji, zamiast zakładać z góry, który jest
  /// właściwy.
  void _handleCurveDetected(double observedDeltaDeg) {
    final profile = _testLine == 'm1' ? _m1BearingProfile : (_testLine == 'm2' ? _m2BearingProfile : null);
    final start = _testStartStation;
    if (profile == null || start == null) return;

    // Zbieżność stacji.distKm z profilem namiaru z tego samego pliku
    // geometrii zakłada, że oba wywodzą się z tego samego kształtu GTFS —
    // prawdziwe dla obecnych danych, ale warte ponownego sprawdzenia, gdyby
    // źródło geometrii kiedyś się zmieniło.
    final startCumulativeM = start.distKm * 1000;
    final rawDistance = _testSpeedService.distanceMeters.value + _testCorrectionMeters;
    final believedProfileDistance = (startCumulativeM + (_testDirectionForward ? rawDistance : -rawDistance))
        .clamp(0.0, profile.totalDistanceMeters);
    final speed = _testSpeedService.velocityMps.value;
    final segmentLength = (speed * CompassService.curveWindow.inSeconds).clamp(20.0, 400.0);

    for (final signedDelta in [observedDeltaDeg, -observedDeltaDeg]) {
      final matchedEnd = findBestMatchingSegmentEnd(
        profile: profile,
        aroundMeters: believedProfileDistance,
        segmentLengthMeters: segmentLength,
        observedDeltaDeg: signedDelta,
        searchRadiusMeters: 200,
      );
      if (matchedEnd != null) {
        final matchedRawDistance =
            _testDirectionForward ? matchedEnd - startCumulativeM : startCumulativeM - matchedEnd;
        setState(() {
          _testCorrectionMeters = matchedRawDistance - _testSpeedService.distanceMeters.value;
          _lastCurveObservedDeg = observedDeltaDeg;
          _lastCurveMatchedDistanceM = matchedEnd;
          _lastCurveMatched = true;
        });
        return;
      }
    }
    setState(() {
      _lastCurveObservedDeg = observedDeltaDeg;
      _lastCurveMatchedDistanceM = null;
      _lastCurveMatched = false;
    });
  }

  /// Miejsce na mapie, w które doprowadziłoby czyste całkowanie akcelerometru
  /// od [_testStartStation] — liniowa interpolacja między dwiema
  /// najbliższymi stacjami (nie pełny kształt toru), bo to narzędzie ma
  /// dawać tylko zgrubną orientację "mniej więcej gdzie", a nie precyzyjną
  /// pozycję. Null, dopóki test się nie zaczął albo brak wybranej linii/stacji.
  Offset? _estimatedMarkerPosition(double distanceMeters) {
    final line = _testLine == 'm1' ? _m1 : (_testLine == 'm2' ? _m2 : null);
    final start = _testStartStation;
    if (line == null || start == null) return null;

    final maxKm = line.stations.last.distKm;
    var targetKm = start.distKm + (_testDirectionForward ? distanceMeters : -distanceMeters) / 1000;
    targetKm = targetKm.clamp(0.0, maxKm);

    for (var i = 0; i < line.stations.length - 1; i++) {
      final a = line.stations[i];
      final b = line.stations[i + 1];
      if (targetKm >= a.distKm && targetKm <= b.distKm) {
        final span = b.distKm - a.distKm;
        final t = span == 0 ? 0.0 : (targetKm - a.distKm) / span;
        return Offset.lerp(a.pos, b.pos, t);
      }
    }
    return targetKm <= line.stations.first.distKm ? line.stations.first.pos : line.stations.last.pos;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final m1Color = isDark ? const Color(0xFF7897FF) : const Color(0xFF1C3FA0);
    final m2Color = isDark ? const Color(0xFFFF8C81) : const Color(0xFFA32620);
    // Panel testowy nawigacji zliczeniowej to narzędzie diagnostyczne —
    // tylko dla administratora aplikacji (isAdmin), nie dla stanowiska.
    final isAdmin = context.watch<AuthProvider>().appUser?.isAdmin ?? false;

    return Scaffold(
      appBar: AppBar(title: const Text('Geometria linii')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  'Rzeczywisty przebieg torów M1 i M2 (nie linia prosta między stacjami) — '
                  'wyprowadzony z oficjalnego feedu GTFS ZTM Warszawa.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
                ),
                const SizedBox(height: 10),
                _Legend(m1Color: m1Color, m2Color: m2Color),
                if (isAdmin) ...[
                  const SizedBox(height: 10),
                  _buildDeadReckoningTestPanel(context),
                ],
                const SizedBox(height: 10),
                Container(
                  height: 480,
                  decoration: BoxDecoration(
                    border: Border.all(color: Theme.of(context).dividerColor),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      WidgetsBinding.instance.addPostFrameCallback(
                        (_) => _fitToView(constraints.biggest),
                      );
                      return InteractiveViewer(
                        transformationController: _transformController,
                        // Bez tego InteractiveViewer wymusza rozmiar dziecka
                        // do rozmiaru widocznego obszaru i przesuwanie w
                        // ogóle nie działa — patrz doc-comment [_fitToView].
                        constrained: false,
                        minScale: 0.2,
                        maxScale: 6,
                        boundaryMargin: const EdgeInsets.all(200),
                        child: SizedBox(
                          width: _canvasSize.width,
                          height: _canvasSize.height,
                          child: GestureDetector(
                            onTapUp: (details) => _handleTap(details.localPosition),
                            child: ValueListenableBuilder<double>(
                              valueListenable: _testSpeedService.distanceMeters,
                              builder: (context, distance, _) => CustomPaint(
                                size: _canvasSize,
                                painter: _MetroGeometryPainter(
                                  m1: _m1!,
                                  m2: _m2!,
                                  z1From: _z1From!,
                                  z1To: _z1To!,
                                  m1Color: m1Color,
                                  m2Color: m2Color,
                                  mutedColor: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.55),
                                  backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                                  textColor: Theme.of(context).colorScheme.onSurface,
                                  estimatePosition: _testStartStation == null
                                      ? null
                                      : _estimatedMarkerPosition(distance + _testCorrectionMeters),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Przeciągnij / uszczypnij, aby przesunąć i przybliżyć. Dotknij stacji, aby zobaczyć odległość.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
                ),
                const SizedBox(height: 12),
                if (_selectedStation != null)
                  Card(
                    child: ListTile(
                      leading: Icon(
                        Icons.circle,
                        size: 16,
                        color: _selectedStation!.line == 'm1' ? m1Color : m2Color,
                      ),
                      title: Text(_selectedStation!.name),
                      subtitle: Text(
                        '${_selectedStation!.distKm.toStringAsFixed(3)} km od stacji początkowej '
                        '(${_selectedStation!.line == 'm1' ? 'Kabaty' : 'Bemowo'})',
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                _StatCard(
                  label: 'M1 · Kabaty – Młociny',
                  color: m1Color,
                  stats: _stats(_m1!),
                ),
                const SizedBox(height: 10),
                _StatCard(
                  label: 'M2 · Bemowo – Bródno',
                  color: m2Color,
                  stats: _stats(_m2!),
                ),
                const SizedBox(height: 10),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Łącznik Z1', style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 6),
                        const Text(
                          'Jedyne fizyczne połączenie torowe M1–M2 (A13 Centrum ↔ V11 przy '
                          'Rondzie ONZ) — tylko służbowe, bez ruchu pasażerskiego. Rzeczywista '
                          'geometria łącznika nie jest publicznie dostępna (brak w GTFS — to tor '
                          'bez kursów rozkładowych); linia na mapie jest tylko poglądowa.',
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Text('STP Kabaty', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Stacja Techniczno-Postojowa — zaplecze techniczne linii M1, siedziba Metra '
                  'Warszawskiego, ul. Wilczy Dół 5 na granicy Lasu Kabackiego.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
                ),
                const SizedBox(height: 10),
                const _StpFactsList(),
                const SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Theme.of(context).dividerColor),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  padding: const EdgeInsets.all(8),
                  child: CustomPaint(
                    size: const Size(double.infinity, 320),
                    painter: _StpKabatyPainter(
                      trackColor: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.65),
                      mainColor: m1Color,
                      hallFillColor: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.06),
                      borderColor: Theme.of(context).dividerColor,
                      textColor: Theme.of(context).colorScheme.onSurface,
                      mutedTextColor: Colors.grey,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Schemat poglądowy na bazie publicznie dostępnych opisów — nie w skali, bez '
                  'oficjalnej numeracji torów/sygnalizatorów.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
                ),
              ],
            ),
    );
  }

  void _handleTap(Offset localPosition) {
    const hitRadius = 30.0;
    for (final line in [_m1!, _m2!]) {
      for (final station in line.stations) {
        if ((station.pos - localPosition).distance <= hitRadius) {
          setState(() => _selectedStation = (line: line.line, name: station.name, distKm: station.distKm));
          return;
        }
      }
    }
  }

  /// Doraźne, zgrubne narzędzie diagnostyczne wyłącznie dla administratora —
  /// patrz doc-comment przy polach _test*. Nigdzie nie zapisywane, nie
  /// powiązane z żadną służbą/rozkładem.
  Widget _buildDeadReckoningTestPanel(BuildContext context) {
    final line = _testLine == 'm1' ? _m1 : (_testLine == 'm2' ? _m2 : null);
    return Card(
      color: Colors.amber.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.my_location, size: 18, color: Colors.amber.shade800),
                const SizedBox(width: 8),
                Text('Test pozycjonowania (dead reckoning)', style: Theme.of(context).textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Tylko dla admina, zgrubne. Wybierz stację startową i kierunek, wciśnij start, '
              'jedź/idź z telefonem — żółty znacznik na mapie pokaże, gdzie system myśli, że jesteś. '
              'Prędkość i kompas testują się tu razem: znacznik "skacze" do dokładnego miejsca na '
              'trasie, gdy wykryty łuk kompasu dopasuje się do geometrii toru.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _testLine,
                    decoration: const InputDecoration(labelText: 'Linia', isDense: true),
                    items: const [
                      DropdownMenuItem(value: 'm1', child: Text('M1')),
                      DropdownMenuItem(value: 'm2', child: Text('M2')),
                    ],
                    onChanged: _testRunning
                        ? null
                        : (v) => setState(() {
                              _testLine = v;
                              _testStartStation = null;
                            }),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: DropdownButtonFormField<({String name, Offset pos, double distKm})>(
                    initialValue: _testStartStation,
                    decoration: const InputDecoration(labelText: 'Stacja startowa', isDense: true),
                    items: line == null
                        ? const []
                        : line.stations
                            .map((s) => DropdownMenuItem(value: s, child: Text(s.name, overflow: TextOverflow.ellipsis)))
                            .toList(),
                    onChanged: _testRunning || line == null ? null : (v) => setState(() => _testStartStation = v),
                  ),
                ),
              ],
            ),
            if (line != null) ...[
              const SizedBox(height: 10),
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment(value: true, label: Text('→ ${line.stations.last.name}')),
                  ButtonSegment(value: false, label: Text('← ${line.stations.first.name}')),
                ],
                selected: {_testDirectionForward},
                onSelectionChanged: _testRunning ? null : (s) => setState(() => _testDirectionForward = s.first),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: _testLine == null || _testStartStation == null
                      ? null
                      : (_testRunning ? _stopTest : _startTest),
                  icon: Icon(_testRunning ? Icons.stop : Icons.play_arrow),
                  label: Text(_testRunning ? 'Zatrzymaj' : 'Start'),
                ),
                const SizedBox(width: 16),
                if (_testStartedAt != null)
                  Expanded(
                    child: ValueListenableBuilder<double>(
                      valueListenable: _testSpeedService.distanceMeters,
                      builder: (context, distance, _) {
                        final elapsed = DateTime.now().difference(_testStartedAt!);
                        final corrected = distance + _testCorrectionMeters;
                        return Text(
                          '${corrected.round()} m · ${elapsed.inMinutes}m ${elapsed.inSeconds % 60}s',
                          style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
                        );
                      },
                    ),
                  ),
              ],
            ),
            if (_testRunning) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  ValueListenableBuilder<double>(
                    valueListenable: _testSpeedService.velocityMps,
                    builder: (context, mps, _) => Text(
                      'Prędkość: ${(mps * 3.6).round()} km/h',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ),
                  const SizedBox(width: 16),
                  ValueListenableBuilder<double?>(
                    valueListenable: _compassService.headingDeg,
                    builder: (context, heading, _) => Text(
                      _compassUnavailable
                          ? 'Kompas: to urządzenie nie ma magnetometru'
                          : heading == null
                              ? 'Kompas: brak odczytu'
                              : 'Kompas: ${heading.round()}°',
                      style: TextStyle(fontSize: 12, color: _compassUnavailable ? Colors.orange : Colors.grey),
                    ),
                  ),
                ],
              ),
              if (_lastCurveObservedDeg != null) ...[
                const SizedBox(height: 4),
                Text(
                  _lastCurveMatched
                      ? 'Ostatni łuk: ${_lastCurveObservedDeg!.toStringAsFixed(0)}° — dopasowano '
                          '(korekta ${_testCorrectionMeters.round()} m, ok. ${_lastCurveMatchedDistanceM!.round()} m od początku linii)'
                      : 'Ostatni łuk: ${_lastCurveObservedDeg!.toStringAsFixed(0)}° — brak dopasowania w oknie wyszukiwania',
                  style: TextStyle(
                    fontSize: 12,
                    color: _lastCurveMatched ? Colors.green.shade700 : Colors.orange.shade800,
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  final Color m1Color;
  final Color m2Color;

  const _Legend({required this.m1Color, required this.m2Color});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 16,
      runSpacing: 6,
      children: [
        _swatch(m1Color, 'M1 · Kabaty – Młociny'),
        _swatch(m2Color, 'M2 · Bemowo – Bródno'),
      ],
    );
  }

  Widget _swatch(Color color, String label) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 18, height: 4, color: color),
          const SizedBox(width: 6),
          Text(label, style: const TextStyle(fontSize: 12)),
        ],
      );
}

class _StatCard extends StatelessWidget {
  final String label;
  final Color color;
  final ({double totalKm, int stationCount, double shortestM, double longestM}) stats;

  const _StatCard({required this.label, required this.color, required this.stats});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                const SizedBox(width: 8),
                Text(label, style: Theme.of(context).textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: 8),
            _row('Długość całkowita', '${stats.totalKm.toStringAsFixed(3)} km'),
            _row('Liczba stacji', '${stats.stationCount}'),
            _row('Najkrótszy odcinek', '${stats.shortestM.round()} m'),
            _row('Najdłuższy odcinek', '${stats.longestM.round()} m'),
          ],
        ),
      ),
    );
  }

  Widget _row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(k, style: const TextStyle(color: Colors.grey, fontSize: 13)),
            Text(v, style: const TextStyle(fontSize: 13, fontFeatures: [FontFeature.tabularFigures()])),
          ],
        ),
      );
}

class _StpFactsList extends StatelessWidget {
  const _StpFactsList();

  static const _facts = [
    ('Powierzchnia', '33 ha, 24 obiekty, ok. 580 000 m³ kubatury'),
    ('Tor doświadczalny', 'ok. 1200 m — badanie parametrów ruchowych taboru bez wjazdu na linię'),
    ('Dostawa taboru', 'bocznica ok. 7 km do stacji PKP Warszawa Okęcie'),
    ('Sterowanie ruchem', 'nastawnia dysponująca „Grzybek” — od 2007 też Centralna Dyspozytornia obu linii'),
    ('Zaplecze', 'elektrowozownia, myjnia z oczyszczalnią ścieków, podstacje trakcyjno-energetyczne, stacja paliw, magazyny'),
  ];

  @override
  Widget build(BuildContext context) {
    return Column(
      children: _facts
          .map(
            (f) => Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(f.$1.toUpperCase(), style: const TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.w600, letterSpacing: 0.4)),
                    const SizedBox(height: 2),
                    Text(f.$2, style: const TextStyle(fontSize: 13)),
                  ],
                ),
              ),
            ),
          )
          .toList(),
    );
  }
}

class _MetroGeometryPainter extends CustomPainter {
  final _ProjectedLine m1;
  final _ProjectedLine m2;
  final Offset z1From;
  final Offset z1To;
  final Color m1Color;
  final Color m2Color;
  final Color mutedColor;
  final Color backgroundColor;
  final Color textColor;
  final Offset? estimatePosition;

  _MetroGeometryPainter({
    required this.m1,
    required this.m2,
    required this.z1From,
    required this.z1To,
    required this.m1Color,
    required this.m2Color,
    required this.mutedColor,
    required this.backgroundColor,
    required this.textColor,
    this.estimatePosition,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = backgroundColor);

    _drawTrack(canvas, m1.shape, m1Color);
    _drawTrack(canvas, m2.shape, m2Color);

    final z1Paint = Paint()
      ..color = mutedColor
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;
    _drawDashedLine(canvas, z1From, z1To, z1Paint);
    canvas.drawCircle(z1From, 4, Paint()..color = backgroundColor);
    canvas.drawCircle(z1From, 4, Paint()..color = mutedColor..style = PaintingStyle.stroke..strokeWidth = 2);
    canvas.drawCircle(z1To, 4, Paint()..color = backgroundColor);
    canvas.drawCircle(z1To, 4, Paint()..color = mutedColor..style = PaintingStyle.stroke..strokeWidth = 2);
    _drawText(canvas, 'Łącznik Z1', (z1From + z1To) / 2 + const Offset(0, -12), mutedColor, 11, bold: true, center: true);

    for (final s in m1.stations) {
      _drawStation(canvas, s.pos, m1Color, s.name);
    }
    for (final s in m2.stations) {
      _drawStation(canvas, s.pos, m2Color, s.name);
    }

    final estimate = estimatePosition;
    if (estimate != null) {
      const estimateColor = Color(0xFFFFC107);
      canvas.drawCircle(estimate, 14, Paint()..color = estimateColor.withValues(alpha: 0.25));
      canvas.drawCircle(estimate, 7, Paint()..color = backgroundColor);
      canvas.drawCircle(estimate, 7, Paint()..color = estimateColor..style = PaintingStyle.stroke..strokeWidth = 3);
      _drawText(canvas, 'szacunek', estimate + const Offset(0, -16), estimateColor, 11, bold: true, center: true);
    }
  }

  void _drawTrack(Canvas canvas, List<Offset> points, Color color) {
    if (points.length < 2) return;
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = backgroundColor.withValues(alpha: 0.6)
        ..strokeWidth = 9
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 5
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  void _drawStation(Canvas canvas, Offset pos, Color color, String name) {
    canvas.drawCircle(pos, 4.5, Paint()..color = backgroundColor);
    canvas.drawCircle(pos, 4.5, Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 2.2);
    _drawText(canvas, name, pos + const Offset(7, -6), textColor, 10);
  }

  void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    const dashLength = 6.0;
    const gapLength = 4.0;
    final total = (b - a).distance;
    final direction = (b - a) / total;
    var covered = 0.0;
    while (covered < total) {
      final start = a + direction * covered;
      final end = a + direction * min(covered + dashLength, total);
      canvas.drawLine(start, end, paint);
      covered += dashLength + gapLength;
    }
  }

  void _drawText(Canvas canvas, String text, Offset pos, Color color, double fontSize, {bool bold = false, bool center = false}) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: fontSize, fontWeight: bold ? FontWeight.w600 : FontWeight.normal)),
      textDirection: TextDirection.ltr,
    )..layout();
    final offset = center ? pos - Offset(painter.width / 2, painter.height) : pos;
    painter.paint(canvas, offset);
  }

  @override
  bool shouldRepaint(covariant _MetroGeometryPainter oldDelegate) =>
      oldDelegate.estimatePosition != estimatePosition;
}

/// Poglądowy schemat układu torowego STP Kabaty na bazie publicznie
/// dostępnych opisów (nie oficjalny rysunek techniczny, bez numeracji
/// torów/sygnalizatorów — te dane nie są publicznie dostępne).
class _StpKabatyPainter extends CustomPainter {
  final Color trackColor;
  final Color mainColor;
  final Color hallFillColor;
  final Color borderColor;
  final Color textColor;
  final Color mutedTextColor;

  _StpKabatyPainter({
    required this.trackColor,
    required this.mainColor,
    required this.hallFillColor,
    required this.borderColor,
    required this.textColor,
    required this.mutedTextColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Cały diagram jest narysowany w stałej przestrzeni logicznej 1000x480 —
    // jedno jednorodne skalowanie (ta sama wartość dla x i y) zamiast
    // osobnego sx/sy, inaczej okręgi wychodzą jako elipsy, a czcionka (którą
    // Canvas skaluje razem z resztą przez ten transform) nie pasuje do
    // odległości między elementami, gdy skala pozioma i pionowa się różnią.
    final scale = min(size.width / 1000, size.height / 480);
    final dx = (size.width - 1000 * scale) / 2;
    canvas.save();
    canvas.translate(dx, 0);
    canvas.scale(scale);

    final trackPaint = Paint()
      ..color = trackColor
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final mainPaint = Paint()
      ..color = mainColor
      ..strokeWidth = 3.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final dashedPaint = Paint()
      ..color = trackColor
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    // Tunel do stacji Kabaty (linia główna)
    canvas.drawLine(const Offset(500, 10), const Offset(500, 130), mainPaint);
    _text(canvas, 'tunel do st. Kabaty', const Offset(512, 40), textColor, 11);
    _text(canvas, '(A1 · koniec linii M1)', const Offset(512, 56), mutedTextColor, 9.5);

    // Wachlarz torów do hali
    for (final dx in [-100.0, -45.0, 0.0, 50.0, 110.0]) {
      final path = Path()
        ..moveTo(500, 130)
        ..quadraticBezierTo(500, 158, 500 + dx * 0.55, 190)
        ..lineTo(500 + dx, 260);
      canvas.drawPath(path, trackPaint);
    }

    // Hala
    const hallRect = Rect.fromLTRB(360, 260, 650, 340);
    canvas.drawRRect(RRect.fromRectAndRadius(hallRect, const Radius.circular(6)), Paint()..color = hallFillColor);
    canvas.drawRRect(RRect.fromRectAndRadius(hallRect, const Radius.circular(6)), Paint()..color = borderColor..style = PaintingStyle.stroke..strokeWidth = 1.5);
    _text(canvas, 'Elektrowozownia', const Offset(505, 292), textColor, 11.5, center: true);
    _text(canvas, 'hala postojowo-naprawcza', const Offset(505, 308), mutedTextColor, 9.5, center: true);

    // Nastawnia
    canvas.drawCircle(const Offset(500, 150), 6.5, Paint()..color = hallFillColor);
    canvas.drawCircle(const Offset(500, 150), 6.5, Paint()..color = trackColor..style = PaintingStyle.stroke..strokeWidth = 1.4);
    _text(canvas, 'nast. „Grzybek”', const Offset(522, 146), textColor, 10.5);

    // Tor doświadczalny
    final expPath = Path()
      ..moveTo(500, 170)
      ..cubicTo(350, 180, 180, 200, 120, 260)
      ..lineTo(120, 330);
    canvas.drawPath(expPath, dashedPaint);
    canvas.drawLine(const Offset(95, 330), const Offset(145, 330), trackPaint);
    _text(canvas, 'tor doświadczalny', const Offset(118, 352), textColor, 10.5, center: true);
    _text(canvas, 'ok. 1200 m', const Offset(118, 367), mutedTextColor, 9.5, center: true);

    // Bocznica PKP Okęcie
    final pkpPath = Path()
      ..moveTo(500, 175)
      ..cubicTo(650, 195, 800, 230, 880, 280)
      ..lineTo(940, 320)
      ..lineTo(985, 345);
    canvas.drawPath(pkpPath, dashedPaint);
    _rotatedText(canvas, 'bocznica do PKP Okęcie', const Offset(660, 240), textColor, 10.5, 18 * pi / 180);
    _rotatedText(canvas, 'ok. 7 km, dostawy taboru', const Offset(660, 262), mutedTextColor, 9.5, 18 * pi / 180);

    _text(canvas, 'Schemat poglądowy — nie w skali, bez oficjalnej numeracji torów.', const Offset(500, 445), mutedTextColor, 9, center: true);

    canvas.restore();
  }

  void _text(Canvas canvas, String text, Offset pos, Color color, double fontSize, {bool center = false}) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: fontSize)),
      textDirection: TextDirection.ltr,
    )..layout();
    final offset = center ? pos - Offset(painter.width / 2, 0) : pos;
    painter.paint(canvas, offset);
  }

  void _rotatedText(Canvas canvas, String text, Offset pos, Color color, double fontSize, double angle) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: fontSize)),
      textDirection: TextDirection.ltr,
    )..layout();
    canvas.save();
    canvas.translate(pos.dx, pos.dy);
    canvas.rotate(angle);
    painter.paint(canvas, Offset.zero);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StpKabatyPainter oldDelegate) => false;
}
