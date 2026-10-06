import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'database_helper.dart';
import 'reseed_id_map.dart';

/// Wczytuje rzeczywisty rozkład jazdy (stacje i obiegi dla M1/M2, cztery typy
/// dni oraz kursy nocne) z pliku assets/schedules.json i zasiewa nim lokalną
/// bazę SQLite przy pierwszym uruchomieniu aplikacji.
class SeedData {
  static const _lineColors = {'M1': '00A651', 'M2': 'D6001E'};

  // Podbij przy każdej poprawce danych w assets/schedules.json, która musi
  // dotrzeć do urządzeń, które już wcześniej zasiały bazę ze starszej wersji
  // pliku — inaczej lokalne dane zostają nawet po wgraniu poprawki.
  // Ponowny zasiew zachowuje id kursów (patrz ReseedIdMap), więc podbicie
  // nie gubi już potwierdzeń ani aktywnej służby.
  // 7: naprawa ostatnich kursów nocnych M1 piątek ob. 3/4/6 — błąd był już w
  //    arkuszu przewoźnika (czasy od A7 liczone z błędnego zaczepu, o 2:03
  //    za wcześnie, A23 puste), importer przeniósł go wiernie.
  static const _schedulesVersion = 7;
  static const _schedulesVersionKey = 'schedules_data_version';

  static Future<void> seedIfEmpty() async {
    final db = await DatabaseHelper.instance.database;
    final prefs = await SharedPreferences.getInstance();

    final lineCount = Sqflite.firstIntValue(
      await db.rawQuery('SELECT COUNT(*) FROM metro_lines'),
    );
    final stopTimesCount = Sqflite.firstIntValue(
      await db.rawQuery('SELECT COUNT(*) FROM stop_times'),
    );
    final versionOutdated = (prefs.getInt(_schedulesVersionKey) ?? 0) != _schedulesVersion;
    // Jeśli linie istnieją, ale nie ma do nich żadnych stacji/godzin, to
    // poprzednie zasiewanie na tym urządzeniu zostało przerwane w połowie
    // (np. przeglądarka ubita w trakcie pierwszego uruchomienia) — dane są
    // uszkodzone i trzeba zasiać od nowa, a nie tylko "uzupełnić braki".
    // versionOutdated obsługuje drugi przypadek: dane są kompletne, ale
    // pochodzą ze starszej, poprawionej później wersji assets/schedules.json.
    final needsSeed = lineCount == 0 || stopTimesCount == 0 || versionOutdated;
    if (needsSeed) {
      await db.transaction((txn) async {
        ReseedIdMap? preserved;
        Map<String, int>? preservedLineIds;
        if (lineCount! > 0) {
          (preserved, preservedLineIds) = await _snapshotIds(txn);
          await _clearSchedules(txn);
        }
        await _seedSchedules(txn, preserved, preservedLineIds);
      });
      await prefs.setInt(_schedulesVersionKey, _schedulesVersion);
    }

    final checklistCount = Sqflite.firstIntValue(
      await db.rawQuery('SELECT COUNT(*) FROM checklists'),
    );
    if (checklistCount == 0) {
      await _seedChecklists(db);
    }
  }

  /// Zapamiętuje id linii i kursów sprzed wyczyszczenia tabel, żeby ten sam
  /// kurs po zasiewie dostał to samo id — patrz ReseedIdMap.
  static Future<(ReseedIdMap, Map<String, int>)> _snapshotIds(DatabaseExecutor db) async {
    final lineIds = <String, int>{};
    final lineNames = <int, String>{};
    for (final row in await db.query('metro_lines', columns: ['id', 'name'])) {
      final id = row['id'] as int;
      final name = row['name'] as String;
      lineIds[name] = id;
      lineNames[id] = name;
    }
    final runs = ReseedIdMap();
    final rows = await db.query(
      'train_runs',
      columns: ['id', 'lineId', 'dayType', 'obiegNumber', 'startSeconds'],
      orderBy: 'id ASC',
    );
    for (final row in rows) {
      final lineName = lineNames[row['lineId'] as int];
      if (lineName == null) continue;
      runs.remember(
        ReseedIdMap.runKey(
          lineName: lineName,
          dayType: row['dayType'] as String,
          obiegNumber: row['obiegNumber'] as String,
          startSeconds: row['startSeconds'] as int?,
        ),
        row['id'] as int,
      );
    }
    return (runs, lineIds);
  }

  static Future<void> _clearSchedules(DatabaseExecutor db) async {
    await db.delete('stop_times');
    await db.delete('train_runs');
    await db.delete('stations');
    await db.delete('metro_lines');
  }

  static Future<void> _seedSchedules(
    DatabaseExecutor db,
    ReseedIdMap? preserved,
    Map<String, int>? preservedLineIds,
  ) async {
    final raw = await rootBundle.loadString('assets/schedules.json');
    final data = json.decode(raw) as Map<String, dynamic>;
    final stations = data['stations'] as Map<String, dynamic>;
    final runs = data['runs'] as Map<String, dynamic>;

    for (final lineName in stations.keys) {
      final oldLineId = preservedLineIds?[lineName];
      final lineId = await db.insert('metro_lines', {
        'id': ?oldLineId,
        'name': lineName,
        'colorHex': _lineColors[lineName] ?? '888888',
      });

      final batch = db.batch();

      for (final station in stations[lineName] as List) {
        final s = station as Map<String, dynamic>;
        batch.insert('stations', {
          'lineId': lineId,
          'code': s['code'],
          'name': s['name'],
          'sequence': s['sequence'],
        });
      }

      final lineRuns = (runs[lineName] as Map<String, dynamic>?) ?? {};
      for (final dayType in lineRuns.keys) {
        for (final run in lineRuns[dayType] as List) {
          final r = run as Map<String, dynamic>;
          final stops = r['stops'] as List;

          int? startSeconds;
          for (final stop in stops) {
            final seconds = (stop as Map<String, dynamic>)['seconds'] as int?;
            if (seconds != null) {
              startSeconds = seconds;
              break;
            }
          }

          final oldRunId = preserved?.take(ReseedIdMap.runKey(
            lineName: lineName,
            dayType: dayType,
            obiegNumber: r['obieg'] as String,
            startSeconds: startSeconds,
          ));
          final runId = await db.insert('train_runs', {
            'id': ?oldRunId,
            'lineId': lineId,
            'dayType': dayType,
            'obiegNumber': r['obieg'],
            'isNight': (r['isNight'] as bool) ? 1 : 0,
            'direction': r['direction'],
            'startSeconds': startSeconds,
          });

          for (var i = 0; i < stops.length; i++) {
            final stop = stops[i] as Map<String, dynamic>;
            batch.insert('stop_times', {
              'runId': runId,
              'sequence': i + 1,
              'stationCode': stop['stationCode'],
              'scheduledSeconds': stop['seconds'],
              'note': stop['note'],
              'estimated': (stop['estimated'] as bool? ?? false) ? 1 : 0,
            });
          }
        }
      }

      await batch.commit(noResult: true);
    }
  }

  static Future<void> _seedChecklists(Database db) async {
    final preRideId = await db.insert('checklists', {
      'name': 'Przed rozpoczęciem służby',
      'category': 'przed_jazda',
    });
    const preRideItems = [
      'Sprawdzenie stanu technicznego pojazdu',
      'Kontrola działania hamulców',
      'Sprawdzenie oświetlenia i sygnalizacji',
      'Weryfikacja łączności z dyspozytorem',
      'Sprawdzenie dokumentacji i rozkładu jazdy',
      'Kontrola stanu kabiny maszynisty',
    ];
    for (var i = 0; i < preRideItems.length; i++) {
      await db.insert('checklist_items', {
        'checklistId': preRideId,
        'sortOrder': i + 1,
        'text': preRideItems[i],
      });
    }

    final postRideId = await db.insert('checklists', {
      'name': 'Po zakończeniu służby',
      'category': 'po_jezdzie',
    });
    const postRideItems = [
      'Zgłoszenie zakończenia służby dyspozytorowi',
      'Sprawdzenie kabiny pod kątem pozostawionych przedmiotów',
      'Odnotowanie usterek zauważonych podczas jazdy',
      'Zabezpieczenie pojazdu zgodnie z procedurą',
    ];
    for (var i = 0; i < postRideItems.length; i++) {
      await db.insert('checklist_items', {
        'checklistId': postRideId,
        'sortOrder': i + 1,
        'text': postRideItems[i],
      });
    }
  }
}
