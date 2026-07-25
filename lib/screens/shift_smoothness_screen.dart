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
    if (isOwn) {
      final local = await _localRepo.getSamplesForShift(widget.shift.id);
      points = _toRelativeSeconds(local);
    } else {
      points = await _syncService.fetchSynced(widget.shift.id);
    }
    if (!mounted) return;
    setState(() {
      _points = points;
      _isOwnShift = isOwn;
      _loading = false;
    });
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
                          painter: _SmoothnessChartPainter(points: _points),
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

  _SmoothnessChartPainter({required this.points});

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()..color = Colors.white.withValues(alpha: 0.03);
    canvas.drawRect(Offset.zero & size, bg);
    if (points.length < 2) return;

    final totalSeconds = points.last.t.clamp(1, 1 << 30);
    var maxValue = 0.1;
    for (final p in points) {
      maxValue = [maxValue, p.max].reduce((a, b) => a > b ? a : b);
    }
    final range = maxValue * 1.2;

    double xFor(int t) => size.width * (t / totalSeconds);
    double yFor(double v) => size.height - (v / range) * size.height;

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

    // Linia średniej.
    final avgPath = Path();
    for (var i = 0; i < points.length; i++) {
      final point = Offset(xFor(points[i].t), yFor(points[i].avg));
      if (i == 0) {
        avgPath.moveTo(point.dx, point.dy);
      } else {
        avgPath.lineTo(point.dx, point.dy);
      }
    }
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
