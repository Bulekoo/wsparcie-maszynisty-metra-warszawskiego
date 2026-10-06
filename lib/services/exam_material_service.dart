import 'dart:convert';
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Materiał egzaminu okresowego pobierany z funkcji chmurowej
/// `getExamMaterial`, a nie z assetów aplikacji.
///
/// Powód: assety Fluttera trafiają do builda webowego, więc każdy, kto znał
/// adres strony, mógł pobrać pytania i grafiki z instrukcji HMI/DDU bez
/// logowania. Funkcja wymaga zalogowanego i zatwierdzonego konta.
///
/// Żeby nie zabrać przy okazji pracy offline (na assetach egzamin działał bez
/// sieci), całość ląduje w pamięci podręcznej na dysku i przy braku sieci
/// używamy jej bez ograniczeń czasowych — świeżości pilnujemy tylko wtedy,
/// gdy sieć jest, a dane są starsze niż [_maxCacheAge].
class ExamMaterialService {
  /// [cacheDir] tylko dla testów — w aplikacji katalog pochodzi z
  /// path_provider (patrz [_cacheDir]).
  ExamMaterialService({@visibleForTesting Directory? cacheDir}) : _cacheDirOverride = cacheDir;

  static const _maxCacheAge = Duration(days: 7);

  final Directory? _cacheDirOverride;

  /// Na webie nie ma dostępu do dysku (path_provider) — tam pamięć podręczna
  /// żyje tyle, co sesja. To akceptowalne: z przeglądarki korzysta się przy
  /// biurku, a nie w tunelu.
  static ExamMaterial? _memoryCache;

  Future<ExamMaterial> load({bool forceRefresh = false}) async {
    if (!forceRefresh) {
      final cached = await readCache();
      if (cached != null && !cached.isStale) return cached;
    }

    try {
      final fresh = await _download();
      await writeCache(fresh);
      return fresh;
    } catch (_) {
      // Brak sieci/funkcja niedostępna — lepiej dać materiał sprzed tygodnia
      // niż pusty ekran egzaminu. Rzucamy dalej tylko, gdy nie ma nic.
      final cached = await readCache();
      if (cached != null) return cached;
      rethrow;
    }
  }

  Future<ExamMaterial> _download() async {
    final callable = FirebaseFunctions.instanceFor(region: 'europe-west1')
        .httpsCallable('getExamMaterial');
    final result = await callable.call<Map<String, dynamic>>();
    final data = result.data;

    final images = <String, Uint8List>{};
    final rawImages = (data['images'] as Map?) ?? const {};
    for (final entry in rawImages.entries) {
      images[entry.key as String] = base64Decode(entry.value as String);
    }

    return ExamMaterial(
      version: data['version'] as String? ?? '',
      questionsJson: jsonEncode(data['questions']),
      images: images,
      fetchedAt: DateTime.now(),
    );
  }

  Future<Directory?> _cacheDir() async {
    final override = _cacheDirOverride;
    if (override != null) return override;
    if (kIsWeb) return null;
    final base = await getApplicationSupportDirectory();
    return Directory(p.join(base.path, 'exam_material'));
  }

  @visibleForTesting
  Future<ExamMaterial?> readCache() async {
    if (kIsWeb && _cacheDirOverride == null) return _memoryCache;
    try {
      final dir = await _cacheDir();
      if (dir == null) return null;
      // Pad między dwoma rename'ami w writeCache (stary katalog już
      // odstawiony na .old, nowy jeszcze nie podmieniony) — przywracamy
      // stary, pełny zestaw zamiast udawać, że nic nie ma.
      final oldDir = Directory('${dir.path}.old');
      if (!dir.existsSync() && oldDir.existsSync()) oldDir.renameSync(dir.path);
      if (!dir.existsSync()) return null;
      final metaFile = File(p.join(dir.path, 'meta.json'));
      final questionsFile = File(p.join(dir.path, 'questions.json'));
      if (!metaFile.existsSync() || !questionsFile.existsSync()) return null;

      final meta = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
      final images = <String, Uint8List>{};
      final imagesDir = Directory(p.join(dir.path, 'images'));
      if (imagesDir.existsSync()) {
        for (final f in imagesDir.listSync(recursive: true).whereType<File>()) {
          images[p.relative(f.path, from: imagesDir.path)] = await f.readAsBytes();
        }
      }
      // Zestaw bez części grafik jest gorszy niż żaden: pytania z
      // sygnalizacji (weto!) bez obrazka są nie do rozwiązania, a świeże
      // fetchedAt sprawiłoby, że nawet przy sieci nie pobralibyśmy nowego.
      final expectedImages = meta['imageCount'] as int?;
      if (expectedImages != null && expectedImages != images.length) return null;

      return ExamMaterial(
        version: meta['version'] as String? ?? '',
        questionsJson: await questionsFile.readAsString(),
        images: images,
        fetchedAt: DateTime.tryParse(meta['fetchedAt'] as String? ?? '') ?? DateTime(2000),
      );
    } catch (_) {
      // Uszkodzona pamięć podręczna nie może blokować egzaminu — pobierzemy
      // materiał na nowo.
      return null;
    }
  }

  /// Zapis jest atomowy z punktu widzenia [readCache]: nowy zestaw powstaje
  /// w całości w katalogu tymczasowym i dopiero potem podmienia stary.
  /// Wcześniej stary katalog był kasowany PRZED zapisem nowego — brak
  /// miejsca w trakcie zapisu grafik (wiele MB) albo ubicie aplikacji
  /// zostawiało zestaw częściowy, który uchodził za poprawny, a działający
  /// offline materiał sprzed tygodnia był już stracony.
  @visibleForTesting
  Future<void> writeCache(ExamMaterial material) async {
    if (kIsWeb && _cacheDirOverride == null) {
      _memoryCache = material;
      return;
    }
    Directory? tmpDir;
    try {
      final dir = await _cacheDir();
      if (dir == null) return;
      tmpDir = Directory('${dir.path}.tmp');
      final oldDir = Directory('${dir.path}.old');
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      tmpDir.createSync(recursive: true);

      await File(p.join(tmpDir.path, 'questions.json')).writeAsString(material.questionsJson);
      await File(p.join(tmpDir.path, 'meta.json')).writeAsString(jsonEncode({
        'version': material.version,
        'fetchedAt': material.fetchedAt.toIso8601String(),
        'imageCount': material.images.length,
      }));

      final imagesDir = Directory(p.join(tmpDir.path, 'images'));
      imagesDir.createSync(recursive: true);
      for (final entry in material.images.entries) {
        final file = File(p.join(imagesDir.path, entry.key));
        file.parent.createSync(recursive: true);
        await file.writeAsBytes(entry.value, flush: true);
      }

      // Dopiero teraz, gdy wszystko jest na dysku, podmiana — dwa rename'y
      // zamiast kasowania, żeby w żadnym momencie nie było "pół zestawu".
      if (oldDir.existsSync()) oldDir.deleteSync(recursive: true);
      if (dir.existsSync()) dir.renameSync(oldDir.path);
      tmpDir.renameSync(dir.path);
      tmpDir = null;
      if (oldDir.existsSync()) oldDir.deleteSync(recursive: true);
    } catch (_) {
      // Nie udało się zapisać (brak miejsca, uprawnienia) — materiał i tak
      // jest już w pamięci tej sesji, więc egzamin zadziała; stary zestaw
      // na dysku zostaje nietknięty. Niedokończony katalog tymczasowy
      // sprzątamy, żeby nie zajmował miejsca, którego właśnie zabrakło.
      try {
        if (tmpDir != null && tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

class ExamMaterial {
  final String version;
  final String questionsJson;
  final Map<String, Uint8List> images;
  final DateTime fetchedAt;

  const ExamMaterial({
    required this.version,
    required this.questionsJson,
    required this.images,
    required this.fetchedAt,
  });

  bool get isStale => DateTime.now().difference(fetchedAt) > ExamMaterialService._maxCacheAge;
}
