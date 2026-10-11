import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Zapis surowego nagrania czujników do plików `seg_0001.csv.gz`,
/// `seg_0002.csv.gz`… w katalogu nagrania (patrz SensorRecorderService).
///
/// Segmenty, a nie jeden plik: aplikacja może zostać zabita przez system w
/// trakcie wielogodzinnej służby, a niedomknięty plik gzip traci końcówkę.
/// Przy segmentach tracimy najwyżej ostatnie kilka minut.
///
/// Format linii (CSV, bez cudzysłowów): `t,typ,pola…`, gdzie `t` to
/// milisekundy od początku nagrania. Linie zaczynające się od `#` to nagłówek
/// (JSON). Opis typów — patrz tool/analyze_sensor_recording.py.
class SensorRecordingWriter {
  SensorRecordingWriter({
    required this.directory,
    required this.header,
    this.segmentLength = const Duration(minutes: 5),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Directory directory;
  final Map<String, Object?> header;
  final Duration segmentLength;
  final DateTime Function() _clock;

  StringBuffer _buffer = StringBuffer();
  IOSink? _fileSink;
  Sink<List<int>>? _gzipSink;
  DateTime? _segmentStartedAt;
  int _segmentIndex = 0;
  int _bytesWritten = 0;
  int _linesWritten = 0;
  bool _closed = false;
  Future<void> _queue = Future.value();

  int get segmentCount => _segmentIndex;

  /// Bajty PRZED kompresją — orientacyjnie, do statusu w UI.
  int get uncompressedBytes => _bytesWritten;
  int get lines => _linesWritten;

  void writeLine(String line) {
    if (_closed) return;
    _buffer.writeln(line);
    _linesWritten++;
  }

  /// Zrzuca bufor na dysk (i w razie potrzeby zaczyna nowy segment).
  /// Wywołania są kolejkowane — bezpieczne przy wołaniu z timera.
  Future<void> flush() => _enqueue(_flushNow);

  /// Zrzuca bufor i domyka bieżący segment (np. gdy aplikacja idzie w tło
  /// i system może ją zabić). Kolejny zapis zacznie nowy segment.
  Future<void> sealSegment() => _enqueue(() async {
        await _flushNow();
        await _closeSegment();
      });

  Future<void> close() {
    final result = _enqueue(() async {
      await _flushNow();
      await _closeSegment();
    });
    _closed = true;
    return result;
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _queue.then((_) => action());
    _queue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _flushNow() async {
    if (_buffer.isEmpty) return;
    final now = _clock();
    if (_gzipSink == null ||
        (_segmentStartedAt != null && now.difference(_segmentStartedAt!) >= segmentLength)) {
      await _closeSegment();
      await _openSegment(now);
    }
    final bytes = utf8.encode(_buffer.toString());
    _buffer = StringBuffer();
    _gzipSink!.add(bytes);
    _bytesWritten += bytes.length;
    await _fileSink!.flush();
  }

  Future<void> _openSegment(DateTime now) async {
    _segmentIndex++;
    await directory.create(recursive: true);
    final name = 'seg_${_segmentIndex.toString().padLeft(4, '0')}.csv.gz';
    final fileSink = File('${directory.path}/$name').openWrite();
    final gzipSink = gzip.encoder.startChunkedConversion(fileSink);
    _fileSink = fileSink;
    _gzipSink = gzipSink;
    _segmentStartedAt = now;
    gzipSink.add(
      utf8.encode(
        '#${jsonEncode({...header, 'segment': _segmentIndex, 'segmentStartedAtEpochMs': now.millisecondsSinceEpoch})}\n',
      ),
    );
  }

  Future<void> _closeSegment() async {
    final gzipSink = _gzipSink;
    final fileSink = _fileSink;
    _gzipSink = null;
    _fileSink = null;
    if (gzipSink == null || fileSink == null) return;
    // Zamknięcie kodera dopisuje stopkę gzip i zamyka plik pod spodem.
    gzipSink.close();
    await fileSink.done;
  }
}

/// Liczba w zapisie zwartym: bez zbędnych zer, ograniczona precyzja — przy
/// milionach wierszy to realna różnica w rozmiarze pliku.
String compactNumber(double v, {int fractionDigits = 4}) {
  if (v.isNaN || v.isInfinite) return '';
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
  var s = v.toStringAsFixed(fractionDigits);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '');
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  }
  if (s == '-0') return '0';
  return s;
}
