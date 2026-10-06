import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/shift_motion_sample_repository.dart';
import '../models/shift.dart';
import '../models/shift_motion_sample.dart';
import '../providers/auth_provider.dart';
import '../services/shift_motion_sample_sync_service.dart';

/// Wykres płynności jazdy (przyspieszanie/wybieg/hamowanie) dla całej służby
/// — z lokalnych, pełnej rozdzielczości danych, gdy to WŁASNA służba, albo z
/// rzadszej, zsynchronizowanej kopii, gdy ogląda ją instruktor/administrator
/// (patrz ShiftMotionSampleSyncService).
class ShiftSmoothnessScreen extends StatefulWidget {
  final Shift shift;

  const ShiftSmoothnessScreen({super.key, required this.shift});

  @override
  State<ShiftSmoothnessScreen> createState() => _ShiftSmoothnessScreenState();
}

class _ShiftSmoothnessScreenState extends State<ShiftSmoothnessScreen> {
  final _localRepo = ShiftMotionSampleRepository();
  final _syncService = ShiftMotionSampleSyncService();

  List<({int t, double avg, double min, double max})> _points = const [];
  List<({int t, String label})> _stationMarkers = const [];
  bool _loading = true;
  bool _isOwnShift = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final appUser = context.read<AuthProvider>().appUser;
    final isOwn = appUser != null && appUser.uid == widget.shift.uid;
    List<({int t, double avg, double min, double max})> points;
    DateTime referenceStart;
    if (isOwn) {
      final local = await _localRepo.getSamplesForShift(widget.shift.id);
      points = _toRelativeSeconds(local);
      // Zegar startowy wykresu to timestamp PIERWSZEJ próbki (patrz
      // _toRelativeSeconds), nie shift.startedAt — nagrywanie ruchu startuje
      // dopiero po (ewentualnym, czasem długim przy pierwszym uruchomieniu)
      // pytaniu o zgodę na czujnik, więc te dwa momenty mogą się różnić o
      // więcej niż ułamek sekundy.
      referenceStart = local.isEmpty
          ? widget.shift.startedAt
          : DateTime.fromMillisecondsSinceEpoch(local.first.timestampMs);
    } else {
      final synced = await _syncService.fetchSynced(widget.shift.id);
      points = synced.points;
      // Ten sam układ odniesienia co wyżej: `t` zsynchronizowanych punktów
      // też liczy się od PIERWSZEJ próbki czujnika (patrz
      // buildSyncedMotionPayload), więc znaczniki stacji muszą startować w
      // tym samym momencie — inaczej instruktor widział hamowanie kilka
      // minut "po" etykiecie stacji. startedAt zostaje wyłącznie dla
      // dokumentów sprzed dodania startMs.
      final startMs = synced.startMs;
      referenceStart = startMs != null
          ? DateTime.fromMillisecondsSinceEpoch(startMs)
          : widget.shift.startedAt;
    }
    final stationMarkers = _buildStationMarkers(referenceStart);
    if (!mounted) return;
    setState(() {
      _points = points;
      _stationMarkers = stationMarkers;
      _isOwnShift = isOwn;
      _loading = false;
    });
  }

  /// Zamienia [Shift.departures] (etykiety "HH:mm:ss", bez daty) na sekundy
  /// względem [referenceStart] — ten sam układ co [_toRelativeSeconds] dla
  /// próbek czujnika, żeby oba dało się nanieść na tę samą oś X. Przejście
  /// przez północ (jazda nocna) traktujemy tak samo jak reszta apki —
  /// wynik ujemny oznacza "przed referenceStart w tej samej dobie
  /// zegarowej", więc dodajemy 24h.
  List<({int t, String label})> _buildStationMarkers(DateTime referenceStart) {
    final startWallSeconds =
        referenceStart.hour * 3600 + referenceStart.minute * 60 + referenceStart.second;
    final result = <({int t, String label})>[];
    for (final d in widget.shift.departures) {
      final parts = d.actualLabel.split(':');
      if (parts.length != 3) continue;
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final s = int.tryParse(parts[2]);
      if (h == null || m == null || s == null) continue;
      var elapsed = (h * 3600 + m * 60 + s) - startWallSeconds;
      if (elapsed < 0) elapsed += 86400;
      result.add((t: elapsed, label: d.stationName));
    }
    return result;
  }

  List<({int t, double avg, double min, double max})> _toRelativeSeconds(List<ShiftMotionSample> samples) {
    if (samples.isEmpty) return const [];
    final startMs = samples.first.timestampMs;
    return samples
        .map(
          (s) => (
            t: ((s.timestampMs - startMs) / 1000).round(),
            avg: s.avgMagnitude,
            min: s.minMagnitude,
            max: s.maxMagnitude,
          ),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Płynność jazdy')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _points.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Brak danych z czujnika dla tej służby (np. zegar punktualności nie był '
                      'otwarty w trakcie jazdy, albo brak zgody na dostęp do czujnika ruchu).',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _isOwnShift
                            ? 'Dane pełnej rozdzielczości (z tego telefonu).'
                            : 'Dane zsynchronizowane (rzadsze niż na telefonie maszynisty).',
                        style: const TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                      const SizedBox(height: 12),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: CustomPaint(
                          size: Size(_chartWidth(), 220),
                          painter: _SmoothnessChartPainter(
                            points: _points,
                            stationMarkers: _stationMarkers,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }

  double _chartWidth() {
    if (_points.isEmpty) return 300;
    const pxPerMinute = 40.0;
    final totalMinutes = _points.last.t / 60;
    return (totalMinutes * pxPerMinute).clamp(300, 20000).toDouble();
  }
}

class _SmoothnessChartPainter extends CustomPainter {
  final List<({int t, double avg, double min, double max})> points;
  final List<({int t, String label})> stationMarkers;

  _SmoothnessChartPainter({required this.points, required this.stationMarkers});

  // Okno ruchomej średniej (w koszykach, po 2s) dla linii trendu — patrz
  // _smoothedAvg. Pasmo min/max zostaje surowe (nie wygładzone), żeby nie
  // zgubić realnych szarpnięć, tylko linia trendu ma być "łagodna".
  static const _smoothingWindow = 5;

  List<double> _smoothedAvg() {
    final result = <double>[];
    for (var i = 0; i < points.length; i++) {
      final lo = (i - _smoothingWindow ~/ 2).clamp(0, points.length - 1);
      final hi = (i + _smoothingWindow ~/ 2).clamp(0, points.length - 1);
      var sum = 0.0;
      for (var j = lo; j <= hi; j++) {
        sum += points[j].avg;
      }
      result.add(sum / (hi - lo + 1));
    }
    return result;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()..color = Colors.white.withValues(alpha: 0.03);
    canvas.drawRect(Offset.zero & size, bg);
    if (points.length < 2) return;

    final totalSeconds = points.last.t.clamp(1, 1 << 30);
    // minValue startuje od 0, nie od pierwszej próbki — przy osi magnitude
    // (zawsze nieujemnej) zostaje na 0, dokładnie jak dawniej. Schodzi
    // poniżej zera tylko przy konkretnej osi ZE ZNAKIEM, gdzie hamowanie
    // daje realnie ujemne wartości.
    var maxValue = 0.1;
    var minValue = 0.0;
    for (final p in points) {
      maxValue = [maxValue, p.max].reduce((a, b) => a > b ? a : b);
      minValue = [minValue, p.min].reduce((a, b) => a < b ? a : b);
    }
    final topBound = maxValue * 1.2;
    final bottomBound = minValue == 0 ? 0.0 : minValue * 1.2;
    final span = topBound - bottomBound;

    double xFor(int t) => size.width * (t / totalSeconds);
    double yFor(double v) => size.height - ((v - bottomBound) / span) * size.height;

    // Siatka pozioma co 30 minut.
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.12)
      ..strokeWidth = 1;
    const gridStepSeconds = 30 * 60;
    for (var t = 0; t <= totalSeconds; t += gridStepSeconds) {
      final x = xFor(t);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
      final hh = (t ~/ 3600).toString().padLeft(2, '0');
      final mm = ((t % 3600) ~/ 60).toString().padLeft(2, '0');
      final painter = TextPainter(
        text: TextSpan(
          text: '$hh:$mm',
          style: const TextStyle(fontSize: 10, color: Colors.grey),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, Offset(x + 2, size.height - 14));
    }

    // Podziałka na stacje — pionowa linia + nazwa (pionowy tekst, czytany
    // z góry w dół) w momencie każdego potwierdzonego odjazdu, żeby dało
    // się odczytać, który fragment przebiegu (rośnie/trzyma/hamuje) należy
    // do którego przystanku, patrz Shift.departures.
    final stationLinePaint = Paint()
      ..color = Colors.tealAccent.withValues(alpha: 0.35)
      ..strokeWidth = 1;
    for (final marker in stationMarkers) {
      if (marker.t < 0 || marker.t > totalSeconds) continue;
      final x = xFor(marker.t);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), stationLinePaint);
      final labelPainter = TextPainter(
        text: TextSpan(
          text: marker.label,
          style: const TextStyle(
            fontSize: 10,
            color: Colors.tealAccent,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      canvas.save();
      canvas.translate(x + 3, 4);
      canvas.rotate(math.pi / 2);
      labelPainter.paint(canvas, Offset.zero);
      canvas.restore();
    }

    // Linia zera — tylko gdy dane realnie schodzą poniżej zera (konkretna
    // oś ZE ZNAKIEM), żeby odróżnić przyspieszanie od hamowania na wykresie.
    if (bottomBound < 0) {
      final zeroY = yFor(0);
      canvas.drawLine(
        Offset(0, zeroY),
        Offset(size.width, zeroY),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.25)
          ..strokeWidth = 1,
      );
    }

    // Pasmo min/max.
    final bandPath = Path();
    for (var i = 0; i < points.length; i++) {
      final point = Offset(xFor(points[i].t), yFor(points[i].max));
      if (i == 0) {
        bandPath.moveTo(point.dx, point.dy);
      } else {
        bandPath.lineTo(point.dx, point.dy);
      }
    }
    for (var i = points.length - 1; i >= 0; i--) {
      bandPath.lineTo(xFor(points[i].t), yFor(points[i].min));
    }
    bandPath.close();
    canvas.drawPath(bandPath, Paint()..color = Colors.deepPurpleAccent.withValues(alpha: 0.15));

    // Linia średniej — łagodzona ruchomą średnią i rysowana krzywymi
    // Béziera przez punkty pośrednie (a nie prostymi odcinkami), żeby dać
    // czytelny, "łagodny" trend zamiast poszarpanego surowego szumu.
    final smoothed = _smoothedAvg();
    final xs = [for (final p in points) xFor(p.t)];
    final ys = [for (final v in smoothed) yFor(v)];
    final avgPath = Path()..moveTo(xs[0], ys[0]);
    for (var i = 0; i < xs.length - 1; i++) {
      final midX = (xs[i] + xs[i + 1]) / 2;
      final midY = (ys[i] + ys[i + 1]) / 2;
      avgPath.quadraticBezierTo(xs[i], ys[i], midX, midY);
    }
    avgPath.lineTo(xs.last, ys.last);
    canvas.drawPath(
      avgPath,
      Paint()
        ..color = Colors.deepPurpleAccent
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _SmoothnessChartPainter oldDelegate) => true;
}
