import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

class DatabaseHelper {
  DatabaseHelper._internal();
  static final DatabaseHelper instance = DatabaseHelper._internal();

  Database? _db;

  Future<Database> get database async {
    _db ??= await _initDatabase();
    return _db!;
  }

  Future<Database> _initDatabase() async {
    // UWAGA: web i native mają OSOBNE liczniki wersji, które przez jeden
    // release (876ad7b, kolumny shiftId/stationName) rozjechały się o 1 —
    // web trafił na 5, native zostało na 4. Nieszkodliwe w praktyce: obie
    // gałęzie i tak wołają ten sam _onCreate przy KAŻDYM wzroście wersji
    // (patrz onUpgrade), więc kolejny bump na dowolnej platformie odtwarza
    // pełny, aktualny schemat i "leczy" zaległość. Mimo to: przy dodawaniu
    // nowej kolumny zawsze podbijaj OBA liczniki, żeby nie polegać na tym
    // samoleczeniu.
    //
    // onUpgrade kasuje i odtwarza WYŁĄCZNIE tabele rozkładu (patrz _dropAll)
    // — są bezszkodnie zasiewane na nowo przez SeedData.seedIfEmpty(). Tabele
    // z danymi użytkownika (potwierdzenia odjazdów, usterki, checklisty, i
    // nowsze poniżej) używają CREATE TABLE IF NOT EXISTS właśnie po to, żeby
    // _onCreate dało się bezpiecznie wołać przy KAŻDEJ aktualizacji bez ich
    // kasowania — wcześniej cały _dropAll obejmował też te tabele, więc każda
    // aktualizacja appki cicho zerowała lokalną historię na telefonie.
    if (kIsWeb) {
      databaseFactory = databaseFactoryFfiWeb;
      return openDatabase(
        'maszynista_metra.db',
        version: 12,
        onCreate: _onCreate,
        onUpgrade: (db, oldVersion, newVersion) async {
          await _dropAll(db);
          await _onCreate(db, newVersion);
        },
      );
    }

    final documentsDir = await getApplicationDocumentsDirectory();
    final path = join(documentsDir.path, 'maszynista_metra.db');

    return openDatabase(
      path,
      version: 11,
      onCreate: _onCreate,
      onUpgrade: (db, oldVersion, newVersion) async {
        await _dropAll(db);
        await _onCreate(db, newVersion);
      },
    );
  }

  Future<void> _dropAll(Database db) async {
    for (final table in [
      'stop_times',
      'train_runs',
      'stations',
      'metro_lines',
    ]) {
      await db.execute('DROP TABLE IF EXISTS $table');
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE metro_lines (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        colorHex TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE stations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        lineId INTEGER NOT NULL,
        code TEXT NOT NULL,
        name TEXT NOT NULL,
        sequence INTEGER NOT NULL,
        FOREIGN KEY (lineId) REFERENCES metro_lines (id)
      )
    ''');

    await db.execute('''
      CREATE TABLE train_runs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        lineId INTEGER NOT NULL,
        dayType TEXT NOT NULL,
        obiegNumber TEXT NOT NULL,
        isNight INTEGER NOT NULL DEFAULT 0,
        direction TEXT,
        startSeconds INTEGER,
        FOREIGN KEY (lineId) REFERENCES metro_lines (id)
      )
    ''');
    await db.execute('CREATE INDEX idx_train_runs_lookup ON train_runs (lineId, dayType, obiegNumber)');

    await db.execute('''
      CREATE TABLE stop_times (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        runId INTEGER NOT NULL,
        sequence INTEGER NOT NULL,
        stationCode TEXT NOT NULL,
        scheduledSeconds INTEGER,
        note TEXT,
        estimated INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (runId) REFERENCES train_runs (id)
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS departure_confirmations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        runId INTEGER NOT NULL,
        stopSequence INTEGER NOT NULL,
        confirmationDate TEXT NOT NULL,
        actualSeconds INTEGER NOT NULL,
        deltaSeconds INTEGER NOT NULL,
        shiftId TEXT,
        stationName TEXT NOT NULL DEFAULT '',
        FOREIGN KEY (runId) REFERENCES train_runs (id)
      )
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_departure_confirmations_unique
        ON departure_confirmations (runId, stopSequence, confirmationDate)
    ''');
    // departure_confirmations jest tabelą danych użytkownika (patrz komentarz
    // wyżej) — CREATE TABLE IF NOT EXISTS nie doda nowej kolumny do już
    // istniejącej tabeli na urządzeniach, które mają ją z wcześniejszej
    // wersji, więc potrzebna jest prawdziwa migracja. _onCreate jest wołane
    // przy KAŻDEJ aktualizacji, więc to ALTER TABLE też — stąd łapanie
    // błędu "kolumna już istnieje" przy drugim i kolejnych uruchomieniach.
    try {
      await db.execute('ALTER TABLE departure_confirmations ADD COLUMN followingDeficitSeconds INTEGER');
    } on DatabaseException catch (e) {
      if (!e.isDuplicateColumnError()) rethrow;
    }

    await db.execute('''
      CREATE TABLE IF NOT EXISTS incidents (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        timestamp TEXT NOT NULL,
        category TEXT NOT NULL,
        severity TEXT NOT NULL,
        location TEXT NOT NULL,
        description TEXT NOT NULL,
        synced INTEGER NOT NULL DEFAULT 0,
        shiftId TEXT,
        isRollingStockFault INTEGER NOT NULL DEFAULT 0,
        trainModelGroup TEXT,
        trainNumber TEXT,
        affectedCars TEXT,
        faultCode TEXT,
        isResolution INTEGER NOT NULL DEFAULT 0,
        resolvesIncidentId TEXT,
        firestoreId TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS checklists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        category TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS checklist_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        checklistId INTEGER NOT NULL,
        sortOrder INTEGER NOT NULL,
        text TEXT NOT NULL,
        FOREIGN KEY (checklistId) REFERENCES checklists (id)
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS checklist_completions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        checklistItemId INTEGER NOT NULL,
        completionDate TEXT NOT NULL,
        checkedAt TEXT NOT NULL,
        FOREIGN KEY (checklistItemId) REFERENCES checklist_items (id)
      )
    ''');

    // Kolejka odroczonych zapisów do Firestore (patrz SyncOutboxService) —
    // dla zapisów "best-effort" (potwierdzenia odjazdów widoczne dla innych
    // maszynistów, log auto-wykryć), które wcześniej po prostu ginęły przy
    // braku sieci zamiast czekać na kolejną okazję.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_outbox (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        collection TEXT NOT NULL,
        docId TEXT NOT NULL,
        operation TEXT NOT NULL,
        payload TEXT NOT NULL,
        createdAt TEXT NOT NULL
      )
    ''');

    // Lokalne próbki akcelerometru z trwającej służby (patrz
    // ShiftMotionSamplingService) — surowe dane do wykresu płynności jazdy;
    // do Firestore trafia dopiero rzadszy, uśredniony wyciąg (patrz
    // ShiftMotionSampleRepository/ShiftProvider).
    await db.execute('''
      CREATE TABLE IF NOT EXISTS shift_motion_samples (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        shiftId TEXT NOT NULL,
        timestampMs INTEGER NOT NULL,
        avgMagnitude REAL NOT NULL,
        minMagnitude REAL NOT NULL,
        maxMagnitude REAL NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_shift_motion_samples_shift
        ON shift_motion_samples (shiftId, timestampMs)
    ''');
  }
}
