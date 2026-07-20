import 'package:sqflite/sqflite.dart';

import 'database_helper.dart';

/// Dane przykładowe (przystanki i orientacyjne odstępy czasowe) do celów
/// demonstracyjnych. Przed użyciem operacyjnym należy podmienić na oficjalny
/// rozkład jazdy operatora.
class SeedData {
  static const _m1Stops = [
    'Kabaty', 'Natolin', 'Imielin', 'Stokłosy', 'Ursynów', 'Służew',
    'Wilanowska', 'Wierzbno', 'Racławicka', 'Pole Mokotowskie', 'Politechnika',
    'Centrum', 'Świętokrzyska', 'Ratusz Arsenał', 'Dworzec Gdański',
    'Plac Wilsona', 'Marymont', 'Słodowiec', 'Stare Bielany', 'Wawrzyszew',
    'Młociny',
  ];

  static const _m2Stops = [
    'Kondratowicka', 'Trocka', 'Targówek Mieszkaniowy', 'Zacisze',
    'Dworzec Wileński', 'Stadion Narodowy', 'Centrum Nauki Kopernik',
    'Powiśle', 'Nowy Świat-Uniwersytet', 'Rondo ONZ',
    'Rondo Daszyńskiego', 'Płocka', 'Księcia Janusza', 'Młynów',
    'Bemowo Ratusz', 'Ulrychów', 'Bemowo',
  ];

  static Future<void> seedIfEmpty() async {
    final db = await DatabaseHelper.instance.database;

    final lineCount = Sqflite.firstIntValue(
      await db.rawQuery('SELECT COUNT(*) FROM metro_lines'),
    );
    if (lineCount == 0) {
      await _seedLine(db, 'M1', '00A651', _m1Stops, 'Kabaty → Młociny',
          startMinutes: 5 * 60 + 12);
      await _seedLine(
          db, 'M1', '00A651', _m1Stops.reversed.toList(), 'Młociny → Kabaty',
          startMinutes: 5 * 60 + 18);
      await _seedLine(db, 'M2', 'D6001E', _m2Stops, 'Kondratowicka → Bemowo',
          startMinutes: 5 * 60 + 6);
      await _seedLine(
          db, 'M2', 'D6001E', _m2Stops.reversed.toList(), 'Bemowo → Kondratowicka',
          startMinutes: 5 * 60 + 9);
    }

    final checklistCount = Sqflite.firstIntValue(
      await db.rawQuery('SELECT COUNT(*) FROM checklists'),
    );
    if (checklistCount == 0) {
      await _seedChecklists(db);
    }
  }

  static Future<void> _seedLine(
    Database db,
    String lineName,
    String colorHex,
    List<String> stops,
    String direction, {
    required int startMinutes,
  }) async {
    var lineId = Sqflite.firstIntValue(await db.rawQuery(
      'SELECT id FROM metro_lines WHERE name = ?',
      [lineName],
    ));
    lineId ??= await db.insert('metro_lines', {'name': lineName, 'colorHex': colorHex});

    final runNumber = '$lineName-$startMinutes';
    final runId = await db.insert('train_runs', {
      'lineId': lineId,
      'runNumber': runNumber,
      'direction': direction,
    });

    for (var i = 0; i < stops.length; i++) {
      await db.insert('stop_times', {
        'runId': runId,
        'sequence': i + 1,
        'stopName': stops[i],
        'scheduledMinutes': startMinutes + i * 2,
      });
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
