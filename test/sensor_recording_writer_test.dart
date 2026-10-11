import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/services/sensor_recorder_service.dart';
import 'package:maszynista_metra/services/sensor_recording_writer.dart';

void main() {
  group('SensorRecordingWriter', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('sensor_rec_test');
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    List<String> readSegment(String name) {
      final bytes = File('${dir.path}/$name').readAsBytesSync();
      return utf8.decode(gzip.decode(bytes)).trim().split('\n');
    }

    test('zapisuje nagłówek i linie do skompresowanego segmentu', () async {
      final writer = SensorRecordingWriter(directory: dir, header: {'recordingId': 'X'});
      writer.writeLine('0,s,0,1,2,3');
      writer.writeLine('40,s,0,1,2,4');
      await writer.close();

      final lines = readSegment('seg_0001.csv.gz');
      expect(lines.first, startsWith('#'));
      final header = jsonDecode(lines.first.substring(1)) as Map<String, dynamic>;
      expect(header['recordingId'], 'X');
      expect(header['segment'], 1);
      expect(lines.sublist(1), ['0,s,0,1,2,3', '40,s,0,1,2,4']);
      expect(writer.lines, 2);
    });

    test('po upływie długości segmentu zaczyna nowy plik', () async {
      var now = DateTime(2026, 10, 11, 8);
      final writer = SensorRecordingWriter(
        directory: dir,
        header: const {},
        segmentLength: const Duration(minutes: 5),
        clock: () => now,
      );
      writer.writeLine('a');
      await writer.flush();
      now = now.add(const Duration(minutes: 2));
      writer.writeLine('b');
      await writer.flush();
      now = now.add(const Duration(minutes: 4));
      writer.writeLine('c');
      await writer.close();

      expect(readSegment('seg_0001.csv.gz').sublist(1), ['a', 'b']);
      expect(readSegment('seg_0002.csv.gz').sublist(1), ['c']);
      expect(writer.segmentCount, 2);
    });

    test('pusty bufor nie tworzy pliku', () async {
      final writer = SensorRecordingWriter(directory: dir, header: const {});
      await writer.close();
      expect(dir.listSync(), isEmpty);
    });
  });

  test('compactNumber skraca liczby bez utraty sensu', () {
    expect(compactNumber(3), '3');
    expect(compactNumber(-0.00001), '0');
    expect(compactNumber(0.12345678), '0.1235');
    expect(compactNumber(1.5), '1.5');
    expect(compactNumber(-2.26, fractionDigits: 1), '-2.3');
    expect(compactNumber(double.nan), '');
  });

  test('fnv1a64Hex zgodny ze wzorcowym FNV-1a 64 (i skryptem analizy)', () {
    expect(fnv1a64Hex(''), 'cbf29ce484222325');
    expect(fnv1a64Hex('a'), 'af63dc4c8601ec8c');
  });
}
