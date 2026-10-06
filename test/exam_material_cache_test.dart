import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/services/exam_material_service.dart';
import 'package:path/path.dart' as p;

ExamMaterial _material(String version, Map<String, Uint8List> images) => ExamMaterial(
      version: version,
      questionsJson: '[{"id":"$version"}]',
      images: images,
      fetchedAt: DateTime(2026, 10, 1),
    );

Uint8List _bytes(int n) => Uint8List.fromList(List.filled(n, 7));

void main() {
  late Directory root;
  late Directory cacheDir;
  late ExamMaterialService service;

  setUp(() {
    root = Directory.systemTemp.createTempSync('exam_cache_test');
    cacheDir = Directory(p.join(root.path, 'exam_material'));
    service = ExamMaterialService(cacheDir: cacheDir);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('zapis i odczyt pełnego zestawu', () async {
    await service.writeCache(_material('v1', {'a.png': _bytes(3), 'sub/b.png': _bytes(5)}));
    final read = await service.readCache();
    expect(read, isNotNull);
    expect(read!.version, 'v1');
    expect(read.images.keys, containsAll(['a.png', p.join('sub', 'b.png')]));
    expect(read.images['a.png'], _bytes(3));
    expect(cacheDir.existsSync(), isTrue);
    expect(Directory('${cacheDir.path}.tmp').existsSync(), isFalse);
    expect(Directory('${cacheDir.path}.old').existsSync(), isFalse);
  });

  test('F083: nieudany zapis nowego zestawu zostawia stary, działający offline', () async {
    await service.writeCache(_material('v1', {'a.png': _bytes(3)}));

    // Nazwa pliku ponad limit systemu plików (255 bajtów) — zapis tej
    // grafiki rzuca w połowie, tak jak brak miejsca na telefonie.
    final badName = '${'x' * 300}.png';
    await service.writeCache(_material('v2', {'ok.png': _bytes(2), badName: _bytes(2)}));

    final read = await service.readCache();
    expect(read, isNotNull, reason: 'stary zestaw nie może zniknąć przez nieudany nowy zapis');
    expect(read!.version, 'v1');
    expect(read.images.keys, ['a.png']);
    expect(Directory('${cacheDir.path}.tmp').existsSync(), isFalse, reason: 'śmieci po nieudanym zapisie sprzątnięte');
  });

  test('F083: zestaw z brakującą grafiką nie uchodzi za poprawny', () async {
    await service.writeCache(_material('v1', {'a.png': _bytes(3), 'b.png': _bytes(4)}));
    File(p.join(cacheDir.path, 'images', 'b.png')).deleteSync();

    expect(await service.readCache(), isNull);
  });

  test('ubicie między dwoma rename\'ami: katalog .old zostaje przywrócony', () async {
    await service.writeCache(_material('v1', {'a.png': _bytes(3)}));
    cacheDir.renameSync('${cacheDir.path}.old');

    final read = await service.readCache();
    expect(read?.version, 'v1');
    expect(cacheDir.existsSync(), isTrue);
  });
}
