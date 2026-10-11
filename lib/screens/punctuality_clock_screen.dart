import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/departure_confirmation_repository.dart';
import '../data/repositories/fleet_repository.dart';
import '../data/repositories/metro_geometry_repository.dart';
import '../data/repositories/schedule_repository.dart';
import '../models/break_option.dart';
import '../models/day_type.dart';
import '../models/departure_confirmation.dart';
import '../models/line_closure.dart';
import '../models/line_reference_profile.dart';
import '../models/line_speed_restriction.dart';
import '../models/metro_line.dart';
import '../models/metro_line_geometry.dart';
import '../models/motion_detection_event.dart';
import '../models/obieg_type.dart';
import '../models/run_confirmation.dart';
import '../models/shift.dart';
import '../models/station.dart';
import '../models/stop_time.dart';
import '../models/szlak_travel_times.dart';
import '../models/terminus_change.dart';
import '../models/train_run.dart';
import '../models/user_role.dart';
import '../providers/auth_provider.dart';
import '../providers/schedule_provider.dart';
import '../providers/shift_provider.dart';
import '../services/active_break_store.dart';
import '../services/adaptive_motion_profile_service.dart';
import '../services/app_notification_service.dart';
import '../services/auto_detect_method_service.dart';
import '../services/beacon_detection_service.dart';
import '../services/beacon_permission_service.dart';
import '../services/beacon_registry_sync_service.dart';
import '../services/break_resume_service.dart';
import '../services/line_closure_sync_service.dart';
import '../services/line_reference_profile_sync_service.dart';
import '../services/line_speed_restriction_sync_service.dart';
import '../services/motion_calibration_service.dart';
import '../services/motion_detection_event_sync_service.dart';
import '../services/motion_detection_service.dart';
import '../services/motion_permission_service.dart';
import '../services/motion_settings_service.dart';
import '../services/sensor_recorder_service.dart';
import '../services/pending_auto_event_store.dart';
import '../services/pending_terminus_change_store.dart';
import '../services/run_confirmation_sync_service.dart';
import '../services/szlak_travel_time_service.dart';
import '../utils/break_stations.dart';
import '../utils/kinematic_leg_distance.dart';
import '../utils/kinematic_leg_profile.dart';
import '../utils/line_closure_truncation.dart';
import '../utils/line_speed_restriction_matching.dart';
import '../utils/service_day_seconds.dart';
import '../utils/station_direction.dart';
import '../utils/train_run_stops.dart';
import '../utils/turnback_stations.dart';
import 'start_shift_screen.dart';

class PunctualityClockScreen extends StatefulWidget {
  const PunctualityClockScreen({super.key});

  @override
  State<PunctualityClockScreen> createState() => _PunctualityClockScreenState();
}

class _PunctualityClockScreenState extends State<PunctualityClockScreen>
    with SingleTickerProviderStateMixin {
  final _confirmationRepo = DepartureConfirmationRepository();
  final _runConfirmationSync = RunConfirmationSyncService();
  final _motionEventSync = MotionDetectionEventSyncService();
  final _motionService = MotionDetectionService();
  final _motionSettings = MotionSettingsService();
  final _motionPermission = MotionPermissionService();
  final _calibrationService = MotionCalibrationService();
  final _beaconService = BeaconDetectionService();
  final _beaconPermission = BeaconPermissionService();
  final _beaconRegistrySync = BeaconRegistrySyncService();
  final _autoDetectMethodService = AutoDetectMethodService();
  final _restrictionSync = LineSpeedRestrictionSyncService();
  final _pendingEventStore = PendingAutoEventStore();
  final _szlakTravelTimeService = SzlakTravelTimeService();
  final _adaptiveMotionProfiles = AdaptiveMotionProfileService();
  final _fleetRepo = FleetRepository();
  final _closureSync = LineClosureSyncService();
  final _referenceProfileSync = LineReferenceProfileSyncService();
  final _scheduleRepository = ScheduleRepository();
  final _geometryRepository = MetroGeometryRepository();
  // Kanoniczna, pełna lista stacji per linia (wg Station.sequence) — do
  // wyliczania skrócenia kursu po zamknięciu odcinka (patrz
  // _recomputeSelectedRun/line_closure_truncation.dart). Odczytana raz,
  // tak samo jak _szlakCache.
  final Map<int, List<Station>> _stationsCache = {};
  // Sesyjny cache czasów przejazdu per linia — odczytane raz z Firestore,
  // nie przy każdej zmianie przystanku (patrz _resolveCooldown). Zmiana przez
  // administratora zadziała po ponownym wejściu na ten ekran/zmianie linii.
  final Map<String, SzlakTravelTimes> _szlakCache = {};
  // Sesyjny cache profili wzorcowych per odcinek (klucz: linia_od_do) — tak
  // samo jak _szlakCache, odczytane raz z Firestore. Null = sprawdzono, brak
  // profilu dla tego odcinka (żeby nie odpytywać Firestore w kółko).
  final Map<String, LineReferenceProfile?> _referenceProfileCache = {};
  // Sesyjny cache geometrii linii (assets/metro_geometry/line_geometry.json,
  // patrz MetroGeometryRepository) — dane statyczne z pakietu appki, ale
  // odczyt+dekodowanie JSON i tak lepiej zrobić raz niż przy każdej zmianie
  // przystanku (patrz _resolveCooldown, model kinematyczny).
  final Map<String, MetroLineGeometry> _geometryCache = {};

  Timer? _timer;
  DateTime _now = DateTime.now();
  // Napędza "płynące" strzałki w _doorSideChangeBar — jeden wspólny,
  // bezustannie powtarzający się kontroler (nie ma znaczenia, że animuje
  // się nawet gdy pasek akurat nie jest widoczny, koszt pomijalny).
  late final AnimationController _doorChangeAnimController;
  // Prawdziwie wybrany kurs (z rozkładu, nigdy skracany bezpośrednio) —
  // wszystkie miejsca wybierające kurs (auto-wybór, przejście do kolejnego
  // kursu, ręczny wybór) przypisują TUTAJ, nigdy do [_selectedRun]. Dzięki
  // temu przywrócenie pełnej trasy po zakończeniu zamknięcia odcinka jest
  // automatyczne — nie trzeba pamiętać oryginału osobno.
  TrainRun? _rawSelectedRun;
  // Wyświetlany/używany kurs — [_rawSelectedRun] po ewentualnym skróceniu do
  // najbliższej stacji z nawrotem (patrz _recomputeSelectedRun,
  // line_closure_truncation.dart). Cała reszta ekranu (lista przystanków,
  // pasek kontekstu, potwierdzanie odjazdu) czyta WYŁĄCZNIE stąd.
  TrainRun? _selectedRun;
  StopTime? _selectedStop;
  Map<int, DepartureConfirmation> _confirmations = {};
  // Surowy tekst z opcjonalnego pola "wg następstwa", widocznego tylko przy
  // pierwszym przystanku kursu w dzień (patrz _buildClockPanel,
  // _parseFollowingDeficitInput) — czytane dopiero w _confirmDeparture, nie
  // trzeba czyścić przy każdej zmianie przystanku: pole samo znika, gdy
  // przystanek przestaje być pierwszym, więc nieaktualna wartość nigdy nie
  // jest widoczna ani odczytywana poza tym jednym momentem.
  String _followingDeficitInput = '';
  // Które auto-wykrycia zostały później poprawione ręcznym potwierdzeniem —
  // patrz MotionDetectionEvent.wasLaterCorrected. Lekka wersja, wystarczająca
  // do orientacyjnego strojenia progów w kafelku administratora. Trwałość
  // ograniczona do TEGO kursu (patrz PendingAutoEventStore) — przetrwa
  // restart appki w trakcie tego samego kursu, ale nie zmianę urządzenia.
  Map<int, String> _pendingAutoEventDocId = {};

  bool _autoDetectEnabled = false;
  double _autoDetectSensitivity = MotionSettingsService.defaultSensitivity;
  MotionAxis _autoDetectAxis = MotionSettingsService.defaultAxis;
  bool _autoDetectAxisInverted = false;
  double _autoDetectQuietTolerance =
      MotionSettingsService.defaultQuietTolerance;
  double _autoDetectQuietDurationSeconds =
      MotionSettingsService.defaultQuietDurationSeconds;
  double _autoDetectMinArmDelayFraction =
      MotionSettingsService.defaultMinArmDelayFraction;
  double _autoDetectMinSustainedMotionSeconds =
      MotionSettingsService.defaultMinSustainedMotionSeconds;
  bool _calibrationModeActive = false;
  AutoDetectMethod _autoDetectMethod = AutoDetectMethodService.defaultMethod;
  // Powód, dla którego BLE akurat teraz nic nie nasłuchuje (np. brak
  // rejestracji beacona dla tej stacji) — wyłącznie do wyświetlenia w panelu,
  // nie steruje żadną logiką.
  String? _beaconStatusMessage;
  // Analogicznie dla metody "profil wzorcowy" — informuje, że dla bieżącego
  // odcinka nie ma jeszcze opublikowanego profilu (wtedy metoda po cichu
  // spada do zwykłego szlaku administratora, patrz _resolveCooldown).
  String? _referenceTraceStatusMessage;
  // Powód, dla którego akcelerometr/profil wzorcowy akurat nic nie
  // nasłuchuje mimo włączonego auto-wykrywania — dziś jeden: strumień
  // czujnika okazał się martwy (patrz MotionDetectionService.onUnavailable,
  // web). Bez tego UI pokazywało zieloną ikonę przy nasłuchu, który nigdy
  // niczego nie wykryje.
  String? _motionStatusMessage;
  // Licznik generacji _applyAutoDetectMethod — każde wywołanie podbija go na
  // starcie i po każdym await sprawdza, czy wciąż jest najnowsze. Metoda jest
  // fire-and-forget i ma w środku kilka await-ów (Firestore/SQLite), więc dwa
  // nakładające się wywołania (szybka zmiana przystanku, potwierdzenie +
  // zmiana kontekstu) kończyły się w dowolnej kolejności: starsze uruchamiało
  // nasłuch z parametrami NIEAKTUALNEGO przystanku, a callback potwierdzał
  // bieżący — zły wynik zamiast braku wyniku.
  int _autoDetectGeneration = 0;
  // Numer ostatniego wywołania [_applyAutoDetectMethod]. Każde wywołanie
  // zaczyna od stop() i dopiero po kilku await (Firestore, geometria,
  // profil taboru) woła start(), a start() jest no-op, gdy detektor już
  // działa — więc bez tego numeru przy dwóch równoległych wywołaniach
  // (np. potwierdzony odjazd z A5, a chwilę później ręczne dotknięcie A7,
  // zanim wrócił getEntry dla A6) wygrywało to, które skończyło PIERWSZE,
  // a starsze dodatkowo nadpisywało profil/estymatę i komunikat parametrami
  // nieaktualnego odcinka: baner „Strefa hamowania" i próg uzbrojenia
  // dotyczyły A5→A6, a detektor na A6→A7 zbroił się za wcześnie.
  // Aktywny profil dla bieżącego odcinka (ustawiany przy okazji odczytu w
  // _resolveCooldown) — zasila wskaźnik strefy hamowania w UI.
  LineReferenceProfile? _activeReferenceProfile;
  // Jak wyżej, ale dla poziomu pośredniego: obliczony model kinematyczny
  // (patrz kinematic_leg_profile.dart) zamiast prawdziwego, nagranego
  // przejazdu. CELOWO osobne pole, nigdy nie wpisywane do
  // _activeReferenceProfile ani do kolekcji line_reference_profiles w
  // Firestore — to ostatnie ma zostać zarezerwowane wyłącznie dla realnych,
  // zweryfikowanych przez administratora nagrań, żeby błędne założenie
  // fizyczne (np. nietypowe ograniczenie prędkości, którego nie znamy) nigdy
  // nie mogło się podszyć pod prawdziwy pomiar. Wzajemnie wykluczające się z
  // _activeReferenceProfile — patrz _resolveCooldown.
  ({int legDurationSeconds, int brakingZoneOnsetSeconds})? _activeKinematicEstimate;
  // Kiedy zaczął się BIEŻĄCY odcinek (ostatnie potwierdzone odjechanie) — do
  // liczenia, czy jesteśmy już w spodziewanej strefie hamowania (patrz
  // _isInReferenceBrakingZone). Ustawiane w _confirmDeparture.
  DateTime? _currentLegStartedAt;
  String? _initializedForShiftId;

  final _breakResumeService = BreakResumeService();
  final _activeBreakStore = ActiveBreakStore();
  ActiveBreak? _activeBreak;
  bool _breakBusy = false;

  // Zmiana kabiny na krańcu linii — patrz _isBlockedByTerminusChange i
  // _confirmDeparture (miejsce, gdzie kurs kończy się i obieg przechodzi do
  // kolejnego). Ten sam wzorzec trwałości co ActiveBreak (przetrwa restart
  // appki), ale celowo bez ETA — patrz doc-comment PendingTerminusChange.
  final _terminusChangeStore = PendingTerminusChangeStore();
  PendingTerminusChange? _pendingTerminusChange;
  bool _breakReminderShownForWeb = false;
  // Do wykrycia PRZEJŚCIA _isBlockedByActiveBreak z true na false w tickerze
  // co sekundę (patrz initState) — samo _isBlockedByActiveBreak jest zawsze
  // aktualne przy każdym buildzie (odblokowuje przycisk potwierdzenia od
  // razu), ale auto-wykrywanie zbroi się tylko wtedy, gdy faktycznie wywołamy
  // _syncMotionDetection — bez tego auto-wykrywanie zostałoby rozbrojone aż
  // do następnej NIEZWIĄZANEJ zmiany stanu (np. zmiany przystanku).
  bool _lastBreakConfirmBlocked = false;

  StreamSubscription<List<LineSpeedRestriction>>? _restrictionsSub;
  List<LineSpeedRestriction> _activeRestrictions = const [];
  // Klucz "restrictionId_stopSequence", żeby to samo ograniczenie na tym
  // samym przystanku powiadamiało tylko raz — czyszczone przy każdej zmianie
  // kursu razem z _pendingAutoEventDocId.
  final Set<String> _notifiedRestrictionKeys = {};

  StreamSubscription<List<LineClosure>>? _closuresSub;
  List<LineClosure> _activeClosures = const [];

  /// Czy [_selectedRun] jest skrócony względem [_rawSelectedRun] — do
  /// pokazania krótkiej informacji przy liście przystanków, żeby maszynista
  /// wiedział, że to nie błąd rozkładu tylko zamknięty odcinek.
  bool get _isRouteTruncated =>
      _rawSelectedRun != null &&
      _selectedRun != null &&
      _selectedRun!.stopTimes.length != _rawSelectedRun!.stopTimes.length;

  /// Czy skład stoi WEWNĄTRZ zamkniętego odcinka (zamknięcie zastało go już
  /// w trakcie jazdy przez ten odcinek, nie dojeżdżał do niego z bezpiecznej
  /// strony — patrz isStationBlockedByClosures). Musi wtedy stać na miejscu
  /// do zakończenia zamknięcia, nie jechać dalej do (i tak już wyciętego z
  /// trasy) kolejnego przystanku — blokuje auto-wykrywanie i ręczne
  /// potwierdzenie odjazdu (patrz _applyAutoDetectMethod / _buildClockPanel).
  bool get _isHeldByClosure {
    final stop = _selectedStop;
    final raw = _rawSelectedRun;
    if (stop == null || raw == null || _activeClosures.isEmpty) return false;
    final stations = _stationsCache[raw.lineId];
    if (stations == null) return false;
    return isStationBlockedByClosures(
      stationCode: stop.stationCode,
      activeClosuresForLine: _activeClosures,
      lineStations: stations,
    );
  }

  /// Czy trwająca zgłoszona przerwa (patrz [_activeBreak]) ma blokować
  /// potwierdzenie odjazdu — maszynisty fizycznie nie ma przy składzie, więc
  /// nie ma czego potwierdzać, dopóki nie zbliża się jego wyliczony powrót.
  /// Odblokowuje się już 10 minut PRZED ETA (ten sam próg co przypomnienie —
  /// patrz _scheduleBreakReminder/_checkWebBreakReminder), na wypadek gdyby
  /// przerwa skończyła się szybciej niż przewidywano, a nie dopiero dokładnie
  /// o czasie ETA. Gdy ETA jest nieznane (przejście na inny obieg po drodze
  /// — patrz BreakResumeService), blokuje bezterminowo aż do ręcznego
  /// anulowania przerwy, bo nie ma żadnego czasu, od którego mogłaby się
  /// sama odblokować.
  bool get _isBlockedByActiveBreak {
    final eta = _activeBreak?.eta;
    if (_activeBreak == null) return false;
    if (eta == null) return true;
    return _now.isBefore(eta.subtract(const Duration(minutes: 10)));
  }

  /// Czy trwa zmiana kabiny na krańcu linii (patrz [_pendingTerminusChange])
  /// — blokuje potwierdzenie odjazdu i CAŁE auto-wykrywanie (żadna metoda),
  /// bo sam czas nie wystarcza, żeby wiedzieć, czy maszynista faktycznie już
  /// jest gotowy w drugiej kabinie (ani, przy odstawieniu, czy wykryty ruch
  /// to jeszcze manewr na tor odstawczy, czy już prawdziwy odjazd z peronu).
  /// Odblokowuje się WYŁĄCZNIE ręcznie (patrz _confirmReadyAfterTerminusChange)
  /// — celowo bez żadnego auto-odblokowania po czasie.
  bool get _isBlockedByTerminusChange => _pendingTerminusChange != null;

  /// Czy bieżący czas jazdy na tym odcinku minął już spodziewany początek
  /// strefy hamowania — z prawdziwego, nagranego profilu wzorcowego
  /// (LineReferenceProfile) albo, w jego braku, z obliczonego modelu
  /// kinematycznego (_activeKinematicEstimate, patrz _resolveCooldown).
  /// Banerowi w UI nie zależy, który z dwóch źródeł akurat trafił — czysto
  /// informacyjne, nie steruje żadną logiką wykrywania (to robi już
  /// armOnlyOnFreshQuiet w MotionDetectionService).
  bool get _isInReferenceBrakingZone {
    final onsetSeconds =
        _activeReferenceProfile?.brakingZoneOnsetSeconds ?? _activeKinematicEstimate?.brakingZoneOnsetSeconds;
    final legStart = _currentLegStartedAt;
    if (_autoDetectMethod != AutoDetectMethod.referenceTrace ||
        onsetSeconds == null ||
        legStart == null) {
      return false;
    }
    return _now.difference(legStart).inSeconds >= onsetSeconds;
  }

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      setState(() => _now = DateTime.now());
      _checkWebBreakReminder();
      final blocked = _isBlockedByActiveBreak;
      if (blocked != _lastBreakConfirmBlocked) {
        _lastBreakConfirmBlocked = blocked;
        if (!blocked) _syncMotionDetection();
      }
    });
    _doorChangeAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
    _loadMotionSettings();
    _loadAutoDetectMethod();
  }

  Future<void> _loadAutoDetectMethod() async {
    final method = await _autoDetectMethodService.getMethod();
    if (!mounted) return;
    setState(() => _autoDetectMethod = method);
    _syncMotionDetection();
  }

  Future<void> _loadMotionSettings() async {
    final enabled = await _motionSettings.isEnabled();
    final sensitivity = await _motionSettings.getSensitivity();
    final axis = await _motionSettings.getAxis();
    final axisInverted = await _motionSettings.getAxisInverted();
    final quietTolerance = await _motionSettings.getQuietTolerance();
    final quietDurationSeconds =
        await _motionSettings.getQuietDurationSeconds();
    final minArmDelayFraction = await _motionSettings.getMinArmDelayFraction();
    final minSustainedMotionSeconds = await _motionSettings
        .getMinSustainedMotionSeconds();
    if (!mounted) return;
    setState(() {
      _autoDetectEnabled = enabled;
      _autoDetectSensitivity = sensitivity;
      _autoDetectAxis = axis;
      _autoDetectAxisInverted = axisInverted;
      _autoDetectQuietTolerance = quietTolerance;
      _autoDetectQuietDurationSeconds = quietDurationSeconds;
      _autoDetectMinArmDelayFraction = minArmDelayFraction;
      _autoDetectMinSustainedMotionSeconds = minSustainedMotionSeconds;
    });
    _syncMotionDetection();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _doorChangeAnimController.dispose();
    _motionService.dispose();
    _calibrationService.dispose();
    _beaconService.dispose();
    _restrictionsSub?.cancel();
    _closuresSub?.cancel();
    super.dispose();
  }

  /// Nasłuch aktywnych ograniczeń prędkości na linii tej służby — na żywo,
  /// żeby nowo potwierdzone ograniczenie od razu było brane pod uwagę bez
  /// ponownego wejścia na zegar.
  void _subscribeToRestrictions(String lineName) {
    _restrictionsSub?.cancel();
    _restrictionsSub = _restrictionSync.watchActiveForLine(lineName).listen((
      restrictions,
    ) {
      if (!mounted) return;
      setState(() => _activeRestrictions = restrictions);
      _checkUpcomingRestriction();
    });
  }

  /// Nasłuch aktywnych zamknięć odcinków na linii tej służby — na żywo, żeby
  /// zgłoszone/zakończone przez instruktora zamknięcie od razu
  /// skróciło/przywróciło wyświetlany kurs bez ponownego wejścia na zegar.
  void _subscribeToClosures(String lineName) {
    _closuresSub?.cancel();
    _closuresSub = _closureSync.watchActiveForLine(lineName).listen((
      closures,
    ) {
      if (!mounted) return;
      setState(() => _activeClosures = closures);
      unawaited(_recomputeSelectedRun());
    });
  }

  /// Przelicza [_selectedRun] z [_rawSelectedRun] + [_activeClosures] (patrz
  /// line_closure_truncation.dart) — jedyne miejsce, które ustawia
  /// [_selectedRun]. Wywoływane po każdej zmianie [_rawSelectedRun] i po
  /// każdej zmianie [_activeClosures].
  Future<void> _recomputeSelectedRun() async {
    final raw = _rawSelectedRun;
    if (raw == null) {
      if (mounted && _selectedRun != null) setState(() => _selectedRun = null);
      _syncMotionDetection();
      return;
    }
    if (_activeClosures.isEmpty) {
      if (mounted && _selectedRun != raw) setState(() => _selectedRun = raw);
      _syncMotionDetection();
      return;
    }
    final schedule = context.read<ScheduleProvider>();
    final matchingLines = schedule.lines.where((l) => l.id == raw.lineId);
    final line = matchingLines.isEmpty ? null : matchingLines.first;
    if (line == null) {
      if (mounted && _selectedRun != raw) setState(() => _selectedRun = raw);
      _syncMotionDetection();
      return;
    }
    var stations = _stationsCache[raw.lineId];
    if (stations == null) {
      stations = await _scheduleRepository.getStations(raw.lineId);
      _stationsCache[raw.lineId] = stations;
    }
    // Stan mógł się zmienić w trakcie oczekiwania na stacje.
    if (!mounted || _rawSelectedRun != raw) return;
    final truncated = applyLineClosureTruncation(
      run: raw,
      activeClosuresForLine: _activeClosures,
      lineStations: stations,
      turnbackStationCodes: turnbackStationsForLine(line.name),
      // Zamknięcie zgłoszone, gdy skład już je minął, nie może obcinać kursu
      // za plecami maszynisty (patrz applyLineClosureTruncation).
      currentStationCode: _selectedStop?.stationCode,
    );
    setState(() => _selectedRun = truncated);
    // Nowo wyznaczone _isHeldByClosure (patrz getter) korzysta z tych samych
    // stacji, które właśnie zostały wczytane/scache'owane wyżej — dopiero
    // teraz odzwierciedla aktualny stan poprawnie.
    _syncMotionDetection();
  }

  /// Sprawdza, czy odcinek między obecnie wybranym przystankiem a następnym
  /// ma aktywne ograniczenie prędkości w kierunku jazdy tego kursu — jeśli
  /// tak i jeszcze nie powiadomiono o TYM ograniczeniu na TYM przystanku,
  /// wysyła powiadomienie (patrz AppNotificationService — web: powiadomienie
  /// przeglądarki, natywnie: lokalne powiadomienie systemowe).
  void _checkUpcomingRestriction() {
    final run = _selectedRun;
    final stop = _selectedStop;
    if (run == null || stop == null || _activeRestrictions.isEmpty) return;
    final next = nextRealStop(run.stopTimes, stop.sequence);
    if (next == null) return;
    final track = runDirectionAtStop(run, stop.sequence);

    for (final restriction in _activeRestrictions) {
      if (!restrictionMatchesLeg(
        restriction: restriction,
        fromStationCode: stop.stationCode,
        toStationCode: next.stationCode,
        track: track,
      )) {
        continue;
      }

      final key = '${restriction.id}_${stop.sequence}';
      if (_notifiedRestrictionKeys.contains(key)) continue;
      _notifiedRestrictionKeys.add(key);
      unawaited(
        AppNotificationService().show(
          title: 'Ograniczenie prędkości',
          body:
              'Zbliżasz się do odcinka Szlak ${restriction.segmentCode}: ${restriction.speedKmh} km/h',
        ),
      );
    }
  }

  /// Naturalny klucz kursu (nie lokalne id z SQLite, które nie przetrwa
  /// reseeda) — używany do trwałego zapisania [_pendingAutoEventDocId] (patrz
  /// PendingAutoEventStore) tak samo jak już robi to MotionDetectionEvent.docId
  /// dla tego samego kursu. Null, gdy kurs nie ma godziny startu (nie powinno
  /// się zdarzyć dla kursu z jakimkolwiek auto-wykryciem — patrz miejsce
  /// wywołania w _confirmDeparture, gdzie ten sam warunek już bramkuje push).
  String? _runKeyFor(MetroLine line, TrainRun run) {
    if (run.startSeconds == null) return null;
    return '${line.name}|${run.dayType}|${run.obiegNumber}|${run.isNight}|${run.startSeconds}';
  }

  /// Odtwarza [_pendingAutoEventDocId] po (ponownym) wejściu na dany kurs —
  /// bezpieczne do wywołania zawsze, nawet dla kursu bez zapisanych danych
  /// (wtedy [PendingAutoEventStore.loadForRun] po prostu zwraca pustą mapę).
  Future<void> _restorePendingAutoEvents(MetroLine line, TrainRun run) async {
    final runKey = _runKeyFor(line, run);
    if (runKey == null) return;
    final restored = await _pendingEventStore.loadForRun(runKey);
    if (!mounted || restored.isEmpty) return;
    // Nie nadpisuj, jeśli w międzyczasie znów zmieniono kurs.
    if (_selectedRun?.id != run.id ||
        _selectedRun?.startSeconds != run.startSeconds) {
      return;
    }
    setState(
      () => _pendingAutoEventDocId = {..._pendingAutoEventDocId, ...restored},
    );
  }

  /// Minimalny/maksymalny czas oczekiwania na uzbrojenie auto-wykrywania dla
  /// pierwszego przystanku kursu (patrz [_resolveCooldown]) — nawet gdy
  /// rozkład mówi "już teraz" (skład spóźniony), obrót na stacji końcowej i
  /// przejście maszynisty do drugiej kabiny fizycznie zajmują co najmniej
  /// tyle czasu; górny limit chroni przed absurdalnie długą blokadą przy
  /// błędnych/brakujących danych rozkładu.
  static const _terminalMinArmDelaySeconds = 90;
  static const _terminalMaxArmDelaySeconds = 600;

  /// Czas (w sekundach), zanim auto-wykrywanie może zareagować ponownie po
  /// odjeździe z poprzedniego przystanku — skonfigurowany przez administratora
  /// per szlak (patrz SzlakTravelTimeService), z powrotem do domyślnych 20s,
  /// gdy administrator nie ustawił jeszcze wartości dla tego odcinka.
  ///
  /// Dla PIERWSZEGO przystanku kursu (previousRealStop == null) zwykły
  /// międzyprzystankowy cooldown nie ma sensu — to albo początek służby, albo
  /// (częściej) powrót po obrocie na stacji końcowej: skład wjeżdża w tory
  /// odstawcze, maszynista bierze telefon do ręki i przechodzi z nim do
  /// drugiej kabiny. Ten spacer sam w sobie wygląda dla akcelerometru jak
  /// ruch składu i fałszywie wyzwalałby wykrycie, a normalny 2,5s próg ciszy
  /// nie ma szans go przetrwać. [minArmDelay] w wyniku jest wtedy ustawiane
  /// wprost na czas do zaplanowanego odjazdu TEGO kursu (z bezpiecznym
  /// minimum/maksimum) zamiast standardowego ułamka cooldownu (patrz
  /// MotionSettingsService.minArmDelayFraction) — cały ten dłuższy postój ma
  /// być poza oknem, w którym cokolwiek może się uzbroić.
  ///
  /// [armOnlyOnFreshQuiet] mówi MotionDetectionService, czy [minArmDelay] ma
  /// liczyć się od TERAZ (postój terminalowy — skład stoi już od dawna, ma
  /// się uzbroić w chwili upłynięcia opóźnienia) czy dopiero od momentu
  /// rozpoczęcia BIEŻĄCEJ ciszy (profil wzorcowy — nieplanowany postój w
  /// tunelu, który zaczął się przed granicą strefy hamowania, nie powinien
  /// dawać szansy na uzbrojenie, nawet jeśli trwa dłużej niż ta granica).
  /// Domyślnie false, zgodnie z dotychczasowym zachowaniem.
  static const _referenceSafetyMarginSeconds = 15;

  /// Stałe fizyczne modelu kinematycznego (patrz kinematic_leg_profile.dart)
  /// — przyspieszenie potwierdzone jako identyczne dla wszystkich 4 typów
  /// taboru metra warszawskiego (Typ81, Metropolis, Inspiro, Varsovia) z
  /// oficjalnych/technicznych źródeł. Opóźnienie hamowania potwierdzone
  /// wprost tylko dla Inspiro/Varsovia — dla pozostałych dwóch typów to
  /// założenie, nie potwierdzony fakt (ten sam rząd wielkości jest bardzo
  /// prawdopodobny, ale warto o tym pamiętać przy ewentualnym dostrajaniu).
  /// Prędkość maksymalna w ruchu pasażerskim — 60 km/h zgodnie z domyślną
  /// praktyką; NIE modeluje rzadkiego przypadku podwyższenia za pozwoleniem
  /// (brak jakiegokolwiek źródła danych o tym, na których odcinkach i kiedy
  /// to obowiązuje) — błąd w tę stronę jest bezpieczny: model przewidziałby
  /// wtedy zbyt PÓŹNY początek hamowania względem realnego, czyli krótszy
  /// margines, nigdy fałszywe uzbrojenie w środku przejazdu.
  static const _kinematicAccelerationMps2 = 1.2;
  static const _kinematicDecelerationMps2 = 1.3;
  static const _kinematicDefaultCruiseSpeedKmh = 60.0;

  /// Poziom pośredni dla metody "profil wzorcowy", gdy administrator jeszcze
  /// nie nagrał prawdziwego przejazdu dla tego konkretnego odcinka — liczy
  /// oczekiwany czas przejazdu i początek strefy hamowania z realnej
  /// odległości (MetroGeometryRepository, dopasowanie po nazwie stacji —
  /// patrz kinematic_leg_distance.dart) i znanej fizyki pociągu, ewentualnie
  /// obniżając prędkość maksymalną, jeśli na tym odcinku akurat obowiązuje
  /// zgłoszone ograniczenie (patrz line_speed_restriction_matching.dart).
  /// Zwraca null, gdy odcinek nie da się rozwiązać (linia spoza M1/M2, albo
  /// nazwa stacji nie występuje w danych geometrii) — wtedy _resolveCooldown
  /// spada dalej, do zwykłego szlaku administratora.
  Future<({int legDurationSeconds, int brakingZoneOnsetSeconds})?> _estimateKinematicProfile(
    MetroLine line,
    TrainRun run,
    StopTime previous,
    StopTime stop,
  ) async {
    final geometryKey = line.name.toLowerCase();
    if (geometryKey != 'm1' && geometryKey != 'm2') return null;

    // Odczytane PRZED jedynym await w tej metodzie — inaczej `context` byłby
    // użyty po asynchronicznej przerwie, co linter słusznie oznacza jako
    // potencjalnie niebezpieczne (widget mógłby się odmontować w międzyczasie).
    final schedule = context.read<ScheduleProvider>();

    var geometry = _geometryCache[geometryKey];
    if (geometry == null) {
      geometry = await _geometryRepository.getLine(geometryKey);
      _geometryCache[geometryKey] = geometry;
    }

    final distanceMeters = legDistanceMeters(
      geometry: geometry,
      fromName: schedule.stationName(previous.stationCode),
      toName: schedule.stationName(stop.stationCode),
    );
    if (distanceMeters == null) return null;

    final track = runDirectionAtStop(run, stop.sequence);
    final restrictedSpeedKmh = lowestRestrictedSpeedKmhForLeg(
      restrictions: _activeRestrictions,
      fromStationCode: previous.stationCode,
      toStationCode: stop.stationCode,
      track: track,
    );
    final cruiseSpeedKmh = restrictedSpeedKmh != null && restrictedSpeedKmh < _kinematicDefaultCruiseSpeedKmh
        ? restrictedSpeedKmh.toDouble()
        : _kinematicDefaultCruiseSpeedKmh;

    return estimateKinematicLegProfile(
      legDistanceMeters: distanceMeters,
      accelerationMps2: _kinematicAccelerationMps2,
      decelerationMps2: _kinematicDecelerationMps2,
      cruiseSpeedMps: cruiseSpeedKmh / 3.6,
    );
  }

  /// [generation] to numer wywołania [_applyAutoDetectMethod], dla którego
  /// liczymy parametry — po każdym await sprawdzamy, czy to wciąż
  /// najnowsze, bo ta metoda ustawia [_activeReferenceProfile] i
  /// [_activeKinematicEstimate] (stan ekranu), a starsze wywołanie kończące
  /// się później nadpisałoby je profilem nieaktualnego odcinka. Wynik dla
  /// nieaktualnego wywołania nie ma znaczenia — wywołujący i tak go odrzuca.
  Future<({Duration cooldown, Duration? minArmDelay, bool armOnlyOnFreshQuiet})> _resolveCooldown(
    MetroLine line,
    TrainRun run,
    StopTime stop,
    int generation,
  ) async {
    const staleResult = (
      cooldown: MotionDetectionService.defaultCooldown,
      minArmDelay: null,
      armOnlyOnFreshQuiet: false,
    );
    final previous = previousRealStop(run.stopTimes, stop.sequence);
    if (previous == null) {
      final startSeconds = run.startSeconds;
      if (startSeconds == null) {
        return (
          cooldown: MotionDetectionService.defaultCooldown,
          minArmDelay: null,
          armOnlyOnFreshQuiet: false,
        );
      }
      final serviceNow = _nowSeconds < 3 * 3600
          ? _nowSeconds + 86400
          : _nowSeconds;
      final remaining = (startSeconds - serviceNow).clamp(
        _terminalMinArmDelaySeconds,
        _terminalMaxArmDelaySeconds,
      );
      final delay = Duration(seconds: remaining);
      return (cooldown: delay, minArmDelay: delay, armOnlyOnFreshQuiet: false);
    }
    if (_autoDetectMethod == AutoDetectMethod.referenceTrace) {
      final key = LineReferenceProfile.docIdFor(line.name, previous.stationCode, stop.stationCode);
      final profile = _referenceProfileCache.containsKey(key)
          ? _referenceProfileCache[key]
          : _referenceProfileCache[key] = await _referenceProfileSync.getEntry(
              line: line.name,
              fromStationCode: previous.stationCode,
              toStationCode: stop.stationCode,
            );
      if (generation != _autoDetectGeneration) return staleResult;
      _activeReferenceProfile = profile;
      if (profile != null) {
        _activeKinematicEstimate = null;
        final minArmSeconds = (profile.brakingZoneOnsetSeconds - _referenceSafetyMarginSeconds).clamp(
          0,
          profile.legDurationSeconds,
        );
        return (
          cooldown: Duration(seconds: profile.legDurationSeconds),
          minArmDelay: Duration(seconds: minArmSeconds),
          armOnlyOnFreshQuiet: true,
        );
      }
      // Brak opublikowanego, prawdziwego profilu dla tego konkretnego
      // odcinka — próbujemy poziomu pośredniego: obliczony model
      // kinematyczny z realnej odległości (patrz MetroGeometryRepository) i
      // znanej fizyki pociągu, zanim spadniemy do najgrubszego poziomu
      // (płaski szlak administratora, bez strefy hamowania w ogóle).
      final estimate = await _estimateKinematicProfile(line, run, previous, stop);
      if (generation != _autoDetectGeneration) return staleResult;
      _activeKinematicEstimate = estimate;
      if (estimate != null) {
        final minArmSeconds = (estimate.brakingZoneOnsetSeconds - _referenceSafetyMarginSeconds).clamp(
          0,
          estimate.legDurationSeconds,
        );
        return (
          cooldown: Duration(seconds: estimate.legDurationSeconds),
          minArmDelay: Duration(seconds: minArmSeconds),
          armOnlyOnFreshQuiet: true,
        );
      }
      // Ani prawdziwego profilu, ani policzalnego modelu (np. odcinek spoza
      // M1/M2, albo nazwa stacji nie pasuje do danych geometrii) — spadamy
      // do zwykłego szlaku administratora poniżej, dokładnie tak jak metoda
      // akcelerometru już robi, gdy nikt jeszcze nie skonfigurował czasu
      // przejazdu.
    }
    var times = _szlakCache[line.name];
    if (times == null) {
      times = await _szlakTravelTimeService.get(line.name);
      _szlakCache[line.name] = times;
    }
    final key =
        stationCodeNumber(previous.stationCode) <=
            stationCodeNumber(stop.stationCode)
        ? previous.stationCode
        : stop.stationCode;
    final seconds = times.secondsFrom(key);
    return (
      cooldown: seconds != null
          ? Duration(seconds: seconds)
          : MotionDetectionService.defaultCooldown,
      minArmDelay: null,
      armOnlyOnFreshQuiet: false,
    );
  }

  /// Uruchamia albo zatrzymuje nasłuchiwanie wybranej metody auto-wykrywania
  /// w zależności od tego, czy funkcja jest włączona i czy jest aktualnie
  /// wybrany przystanek bez potwierdzonego jeszcze dzisiaj odjazdu. Tylko
  /// JEDNA metoda naraz — obie sterują tym samym callbackiem, więc
  /// uruchomienie obu podwajałoby wykrycia. Fire-and-forget: metoda BLE
  /// wymaga odczytu z Firestore, więc realna praca jest asynchroniczna, ale
  /// wszystkie miejsca wywołania w tym pliku nie czekają na wynik (tak samo
  /// jak wcześniej, gdy ta funkcja była w pełni synchroniczna).
  void _syncMotionDetection() {
    unawaited(_applyAutoDetectMethod());
  }

  Future<void> _applyAutoDetectMethod() async {
    final stop = _selectedStop;
    final run = _selectedRun;
    final alreadyConfirmed =
        stop != null && _confirmations[stop.sequence] != null;

    // Diagnostyka: co jest „następnym odjazdem" w danej chwili — punkt
    // odniesienia do analizy nagrania czujników (no-op, gdy nie nagrywa).
    if (stop != null && run != null) {
      SensorRecorderService.instance.mark('stop_selected', {
        'obieg': run.obiegNumber,
        'dayType': run.dayType,
        'isNight': run.isNight,
        'runStartSeconds': run.startSeconds,
        'stopSequence': stop.sequence,
        'stationCode': stop.stationCode,
        'scheduledSeconds': stop.scheduledSeconds,
        'alreadyConfirmed': alreadyConfirmed,
        'autoDetectEnabled': _autoDetectEnabled,
        'autoDetectMethod': _autoDetectMethod.name,
      });
    }

    final generation = ++_autoDetectGeneration;
    // Po każdym await: przestarzałe wywołanie NIGDY nie może dojść do
    // start() ani setState — patrz komentarz przy _autoDetectGeneration.
    bool stale() => !mounted || generation != _autoDetectGeneration;

    _motionService.stop();
    _beaconService.stop();
    if (stale()) return;
    if (_beaconStatusMessage != null ||
        _referenceTraceStatusMessage != null ||
        _motionStatusMessage != null ||
        _activeReferenceProfile != null ||
        _activeKinematicEstimate != null) {
      setState(() {
        _beaconStatusMessage = null;
        _referenceTraceStatusMessage = null;
        _motionStatusMessage = null;
        _activeReferenceProfile = null;
        _activeKinematicEstimate = null;
      });
    }

    // W trakcie kalibracji CELOWO nie uruchamiamy żywego auto-wykrywania na
    // starym/aktualnym progu — inaczej ono samo (auto:true) potwierdzałoby
    // odjazd pierwsze, zanim maszynista zdąży kliknąć ręcznie, a próbki
    // kalibracyjne liczą się wyłącznie z ręcznych potwierdzeń (patrz
    // MotionCalibrationService) — licznik "Próbka X/3" w ogóle by nie ruszył.
    if (!_autoDetectEnabled ||
        stop == null ||
        run == null ||
        alreadyConfirmed ||
        _calibrationModeActive ||
        _isHeldByClosure ||
        _isBlockedByActiveBreak ||
        _isBlockedByTerminusChange) {
      return;
    }

    final schedule = context.read<ScheduleProvider>();
    final matchingLines = schedule.lines.where((l) => l.id == run.lineId);
    final line = matchingLines.isEmpty ? null : matchingLines.first;

    if (_autoDetectMethod == AutoDetectMethod.accelerometer ||
        _autoDetectMethod == AutoDetectMethod.referenceTrace) {
      final ({Duration cooldown, Duration? minArmDelay, bool armOnlyOnFreshQuiet}) resolved;
      if (line == null) {
        resolved = (
          cooldown: MotionDetectionService.defaultCooldown,
          minArmDelay: null,
          armOnlyOnFreshQuiet: false,
        );
      } else {
        resolved = await _resolveCooldown(line, run, stop, generation);
      }
      // Jawne `mounted` (nie tylko stale()) — linter use_build_context_synchronously
      // widzi tylko dosłowny warunek przed użyciem context poniżej.
      if (!mounted || stale()) return;
      final cooldown = resolved.cooldown;
      if (_autoDetectMethod == AutoDetectMethod.referenceTrace) {
        setState(() {
          _referenceTraceStatusMessage = _activeReferenceProfile != null
              ? null
              : _activeKinematicEstimate != null
                  ? 'Brak nagranego profilu — użyty obliczony model kinematyczny (niezweryfikowany rzeczywistym przejazdem)'
                  : 'Brak profilu wzorcowego dla tego odcinka — użyte zostaną ustawienia ręczne';
        });
      }

      // Nauczony per model taboru profil (patrz AdaptiveMotionProfile) —
      // nadpisuje globalną czułość/tolerancję TYLKO gdy ma już wystarczająco
      // próbek, żeby mu zaufać; w przeciwnym razie (nowy model, brak nauki
      // albo tryb "dowolny kierunek") zostają zwykłe ustawienia globalne,
      // dokładnie tak jak dotychczas.
      var sensitivity = _autoDetectSensitivity;
      var quietTolerance = _autoDetectQuietTolerance;
      if (_autoDetectAxis != MotionAxis.magnitude) {
        final trainNumber = context.read<ShiftProvider>().currentTrainNumber;
        if (trainNumber != null && trainNumber.isNotEmpty) {
          final train = await _fleetRepo.findTrainByNumber(trainNumber);
          if (stale()) return;
          if (train != null) {
            final profile = await _adaptiveMotionProfiles.get(
              train.modelGroup,
            );
            if (profile != null && profile.isTrusted) {
              sensitivity = profile.derivedSensitivity;
              quietTolerance = profile.derivedQuietTolerance;
            }
          }
        }
      }
      if (stale()) return;

      _motionService.start(
        sensitivity: sensitivity,
        axis: _autoDetectAxis,
        axisInverted: _autoDetectAxisInverted,
        cooldown: cooldown,
        quietTolerance: quietTolerance,
        quietPeriod: Duration(
          milliseconds: (_autoDetectQuietDurationSeconds * 1000).round(),
        ),
        // Chroni przed nieplanowanym postojem tuż po odjeździe (np.
        // sygnałowym w tunelu) — patrz MotionSettingsService.minArmDelayFraction.
        // Dla pierwszego przystanku kursu (obrót na stacji końcowej) [resolved]
        // ma już gotowe, dużo dłuższe opóźnienie liczone wprost z rozkładu
        // (patrz _resolveCooldown) — używane bez przemnażania przez ułamek.
        minArmDelay:
            resolved.minArmDelay ??
            Duration(
              milliseconds: (cooldown.inMilliseconds *
                      _autoDetectMinArmDelayFraction)
                  .round(),
            ),
        // Odróżnia krótki mechaniczny wstrząs (np. zamknięcie drzwi w
        // Alstomach) od prawdziwego, utrzymującego się przyspieszania
        // składu — patrz MotionSettingsService.minSustainedMotionSeconds.
        minSustainedMotion: Duration(
          milliseconds: (_autoDetectMinSustainedMotionSeconds * 1000).round(),
        ),
        // Tylko dla profilu wzorcowego: [minArmDelay] wyliczony z realnego
        // przejazdu ma znaczyć "dopiero cisza, która zaczyna się PO tej
        // granicy" — patrz doc-comment armOnlyOnFreshQuiet w
        // MotionDetectionService. Dla zwykłego akcelerometru zachowanie
        // zostaje bez zmian (postój terminalowy musi uzbroić się "teraz",
        // niezależnie kiedy zaczęła się cisza).
        armOnlyOnFreshQuiet: resolved.armOnlyOnFreshQuiet,
        onDepartureDetected: _onAutoDepartureDetected,
        // Martwy strumień czujnika (web) — serwis już się zwinął, tu tylko
        // gasimy zieloną ikonę i mówimy maszyniście, żeby NIE polegał na
        // auto-wykrywaniu na tym urządzeniu.
        onUnavailable: () {
          if (stale()) return;
          setState(
            () => _motionStatusMessage =
                'Czujnik ruchu nie dostarcza odczytów — auto-wykrywanie NIE działa na tym '
                'urządzeniu (w przeglądarce potrzebna jest aplikacja natywna). Potwierdzaj odjazdy ręcznie.',
          );
        },
        // Watchdog wyłącznie na web — natywnie aplikacja w tle nie dostaje
        // próbek i watchdog uznałby żywy czujnik za martwy (patrz
        // MotionDetectionService.defaultWatchdogTimeout).
        watchdogTimeout: kIsWeb ? MotionDetectionService.defaultWatchdogTimeout : null,
        onFallbackToRawAccelerometer: () {
          if (stale()) return;
          setState(
            () => _motionStatusMessage =
                'Telefon nie ma czujnika przyspieszenia liniowego (brak żyroskopu) — '
                'auto-wykrywanie działa na surowym akcelerometrze, mniej dokładnie.',
          );
        },
      );
      return;
    }

    // BLE — natywnie tylko.
    if (kIsWeb) {
      if (mounted) {
        setState(
          () => _beaconStatusMessage =
              'Beacon BLE niedostępny w wersji przeglądarkowej',
        );
      }
      return;
    }
    final track = runDirectionAtStop(run, stop.sequence);
    if (line == null || track == null) {
      if (mounted) {
        setState(
          () => _beaconStatusMessage =
              'Nie można ustalić kierunku jazdy na tym przystanku',
        );
      }
      return;
    }
    final entry = await _beaconRegistrySync.getEntry(
      line: line.name,
      stationCode: stop.stationCode,
      track: track,
    );
    if (stale()) return;
    if (entry == null) {
      setState(
        () => _beaconStatusMessage =
            'Brak zarejestrowanego beacona dla tej stacji/kierunku',
      );
      return;
    }
    final cooldown = (await _resolveCooldown(line, run, stop, generation)).cooldown;
    if (stale()) return;
    try {
      await _beaconService.start(
        matchIdentifier: entry.matchIdentifier,
        cooldown: cooldown,
        onDepartureDetected: _onAutoDepartureDetected,
      );
    } catch (_) {
      // Wyłączony Bluetooth albo brak uprawnień do skanowania — serwis już
      // się zwinął (isActive == false); bez tego komunikatu maszynista
      // widział "Nasłuchuję…" przy nasłuchu, który nie miał prawa zadziałać.
      if (stale()) return;
      setState(
        () => _beaconStatusMessage =
            'Nie udało się uruchomić skanowania BLE — włącz Bluetooth i sprawdź '
            'uprawnienia aplikacji (Urządzenia w pobliżu / lokalizacja).',
      );
      return;
    }
    if (!stale()) setState(() {});
  }

  void _onAutoDepartureDetected() {
    SensorRecorderService.instance.mark('auto_detector_fired', {
      'method': _autoDetectMethod.name,
      'stopSequence': _selectedStop?.sequence,
      'stationCode': _selectedStop?.stationCode,
    });
    if (!mounted) return;
    _confirmDeparture(auto: true);
  }

  void _selectStop(StopTime? stop) {
    setState(() => _selectedStop = stop);
    _syncMotionDetection();
    _checkUpcomingRestriction();
  }

  int get _nowSeconds => _now.hour * 3600 + _now.minute * 60 + _now.second;

  /// Różnica kołowa (w sekundach) między teraz a godziną z rozkładu,
  /// uwzględniająca kursy przechodzące przez północ.
  int _circularDelta(int scheduled) {
    var delta = _nowSeconds - (scheduled % 86400);
    if (delta > 43200) delta -= 86400;
    if (delta < -43200) delta += 86400;
    return delta;
  }

  int? get _deltaSeconds {
    final stop = _selectedStop;
    if (stop == null || stop.scheduledSeconds == null) return null;
    return _circularDelta(stop.scheduledSeconds!);
  }

  /// Dług/nadwyżka względem następstwa, zgłoszone RĘCZNIE przez maszynistę
  /// przy odjeździe z pierwszego przystanku BIEŻĄCEGO kursu (patrz
  /// DepartureConfirmation.followingDeficitSeconds — apka nie ma dostępu do
  /// systemu sterowania ruchem, więc nie wyliczy tego sama, tylko z ekranu
  /// stacyjnego, który maszynista czyta na Kabatach/Młocinach, analogicznie
  /// M2). Wyprowadzone z [_confirmations], nie osobny stan — poprawnie
  /// przetrwa powrót na ten ekran w trakcie tego samego kursu bez
  /// duplikowania logiki resetowania, którą [_confirmations] i tak już ma.
  int? get _legStartFollowingDeficit {
    final run = _selectedRun;
    if (run == null || run.isNight || run.stopTimes.isEmpty) return null;
    return _confirmations[run.stopTimes.first.sequence]?.followingDeficitSeconds;
  }

  /// Opóźnienie względem rozkładu w chwili odjazdu z pierwszego przystanku
  /// bieżącego kursu — punkt odniesienia do przeliczenia [_legStartFollowingDeficit]
  /// na bieżąco (patrz [_followingDeltaSeconds]).
  int? get _legStartScheduleDelta {
    final run = _selectedRun;
    if (run == null || run.stopTimes.isEmpty) return null;
    return _confirmations[run.stopTimes.first.sequence]?.deltaSeconds;
  }

  /// Bieżący, projektowany dług względem następstwa — bez ponownego pytania
  /// maszynisty o kolejne odczyty z ekranu stacyjnego. Działa, bo obie
  /// wielkości poruszają się razem z tego samego powodu: każda minuta
  /// odrobiona względem ROZKŁADU w trakcie tego odcinka to dokładnie minuta
  /// odrobiona względem następstwa, z którym maszynista wystartował (patrz
  /// kontekst w planie/rozmowie z użytkownikiem — zweryfikowane na
  /// konkretnym przykładzie: cel 2:00, rzeczywisty 3:00 przy odjeździe).
  /// Null zawsze w nocy i zawsze, dopóki nic nie zgłoszono na starcie
  /// bieżącego kursu.
  int? get _followingDeltaSeconds {
    final legStartDeficit = _legStartFollowingDeficit;
    final legStartDelta = _legStartScheduleDelta;
    final currentDelta = _deltaSeconds;
    if (legStartDeficit == null || legStartDelta == null || currentDelta == null) return null;
    return legStartDeficit + (currentDelta - legStartDelta);
  }

  /// Czy [_selectedStop] to pierwszy prawdziwy przystanek [_selectedRun] w
  /// dzień — jedyny moment, w którym pole "wg następstwa" ma sens (patrz
  /// _buildFollowingDeficitInput, _confirmDeparture).
  bool get _isAtTerminusDeparture {
    final run = _selectedRun;
    final stop = _selectedStop;
    if (run == null || stop == null || run.isNight) return false;
    return previousRealStop(run.stopTimes, stop.sequence) == null;
  }

  /// Parsuje ręczny wpis "wg następstwa" (np. "+1:00", "-0:30", "90") na
  /// sekundy ze znakiem. Puste albo nieparsowalne pole = null — celowo bez
  /// błędu blokującego potwierdzenie, to pole jest opcjonalne.
  int? _parseFollowingDeficitInput(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final negative = text.startsWith('-');
    final body = (negative || text.startsWith('+')) ? text.substring(1) : text;
    final parts = body.split(':');
    int? seconds;
    if (parts.length == 2) {
      final m = int.tryParse(parts[0].trim());
      final s = int.tryParse(parts[1].trim());
      if (m != null && s != null) seconds = m * 60 + s;
    } else if (parts.length == 1) {
      seconds = int.tryParse(parts[0].trim());
    }
    if (seconds == null) return null;
    return negative ? -seconds : seconds;
  }

  String get _clockLabel {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(_now.hour)}:${two(_now.minute)}:${two(_now.second)}';
  }

  /// Wybiera "aktualny" kurs danego obiegu: ostatni, który już się rozpoczął
  /// (z tolerancją na kursy nocne przechodzące przez północ), a jeśli żaden
  /// się jeszcze nie zaczął — pierwszy kurs dnia.
  TrainRun? _autoSelectRun(List<TrainRun> runs) {
    if (runs.isEmpty) return null;
    final serviceNow = serviceDaySeconds(_nowSeconds);
    TrainRun? best;
    for (final run in runs) {
      final start = run.startSeconds;
      if (start == null) continue;
      // Kursy po północy mają [start] zapisany jako goła godzina zegarowa
      // (np. 720 = 0:12), więc trzeba go tak samo przesunąć o dobę jak
      // [serviceNow] wyżej, inaczej wypadałby "już dawno rozpoczęty" o
      // każdej porze dnia. Celowo po godzinie, nie po fladze isNight — ta w
      // danych nie jest wiarygodna (patrz service_day_seconds.dart); z flagą
      // kurs 00:02 w dzień powszedni sortował się na początek i o 00:05
      // zegar wybierał zakończony kurs 23:16.
      final effectiveStart = serviceDaySeconds(start);
      if (effectiveStart <= serviceNow) {
        best = run;
      }
    }
    return best ?? runs.first;
  }

  /// Przystanek, od którego maszynista powinien wznowić po (ponownym)
  /// wejściu na ten kurs — pierwszy z rozkładowym czasem PO ostatnio
  /// potwierdzonym odjeździe, wg tej samej kolejności co przejście do
  /// kolejnego przystanku w [_confirmDeparture]. Null, gdy na tym kursie nie
  /// potwierdzono jeszcze żadnego odjazdu (wymaga ręcznego wskazania — np.
  /// pierwsze wejście na zegar w tej służbie) albo gdy to już ostatni
  /// przystanek kursu.
  StopTime? _resumeStopAfterConfirmations(
    TrainRun run,
    Map<int, DepartureConfirmation> confirmations,
  ) {
    if (confirmations.isEmpty) return null;
    final lastConfirmedSequence = confirmations.keys.reduce(
      (a, b) => a > b ? a : b,
    );
    return nextRealStop(run.stopTimes, lastConfirmedSequence);
  }

  Future<void> _onObiegSelected(ScheduleProvider schedule, String obiegNumber) async {
    await schedule.selectObieg(obiegNumber);
    final autoRun = _autoSelectRun(schedule.runsForObieg);
    setState(() {
      _rawSelectedRun = autoRun;
      _selectedStop = null;
      _confirmations = {};
      _pendingAutoEventDocId = {};
      _notifiedRestrictionKeys.clear();
      _currentLegStartedAt = null;
    });
    unawaited(_recomputeSelectedRun());
    if (autoRun != null) {
      await _loadConfirmations(autoRun);
      final autoRunLines = schedule.lines.where((l) => l.id == autoRun.lineId);
      if (autoRunLines.isNotEmpty) {
        unawaited(_restorePendingAutoEvents(autoRunLines.first, autoRun));
      }
    }
    // Krótkie opuszczenie zegara (np. zgłoszenie usterki) i powrót tworzy
    // nową instancję ekranu, która bez tego znów zaczynałaby od zera —
    // odjazdy potwierdzone przed wyjściem są jednak trwałe (Firestore/SQLite,
    // patrz [_confirmationRepo]), więc wracamy do stacji zaraz po ostatnim
    // potwierdzonym odjeździe zamiast każąc wybierać ją ponownie.
    if (!mounted || _rawSelectedRun != autoRun || autoRun == null) return;
    final resumeStop = _resumeStopAfterConfirmations(
      _selectedRun ?? autoRun,
      _confirmations,
    );
    if (resumeStop != null) {
      setState(() {
        _selectedStop = resumeStop;
        _currentLegStartedAt = DateTime.now();
      });
      _syncMotionDetection();
      _checkUpcomingRestriction();
    }
  }

  Future<void> _loadConfirmations(TrainRun run) async {
    if (run.id == null) return;
    final confirmations = await _confirmationRepo.getConfirmationsForRun(
      run.id!,
    );
    if (!mounted || run != _rawSelectedRun) return;
    setState(() => _confirmations = confirmations);
  }

  Future<void> _confirmDeparture({bool auto = false}) async {
    final run = _selectedRun;
    final stop = _selectedStop;
    final delta = _deltaSeconds;
    if (run?.id == null || stop == null || delta == null) return;

    // Dług/nadwyżka wg następstwa — tylko gdy TEN konkretny odjazd jest
    // faktycznie z pierwszego przystanku kursu w dzień (patrz doc-comment
    // przy _legStartFollowingDeficit); w przeciwnym razie pole i tak nie
    // było widoczne w UI, ale i tak nie ufamy samej treści pola bez
    // ponownego sprawdzenia tego warunku tutaj. Czyszczone od razu po
    // odczytaniu, żeby nieaktualny wpis nie "przeciekł" do kolejnego kursu.
    final followingDeficit = (!run!.isNight && previousRealStop(run.stopTimes, stop.sequence) == null)
        ? _parseFollowingDeficitInput(_followingDeficitInput)
        : null;
    _followingDeficitInput = '';

    final schedule = context.read<ScheduleProvider>();
    final stationName = schedule.stationName(stop.stationCode);
    final shiftId = context.read<ShiftProvider>().activeShift?.id;

    // Diagnostyka: „prawda" dla analizy nagrania czujników — ręczne
    // potwierdzenie = moment, który maszynista uznał za odjazd.
    SensorRecorderService.instance.mark('departure_confirmed', {
      'auto': auto,
      'method': auto ? _autoDetectMethod.name : 'manual',
      'obieg': run.obiegNumber,
      'runStartSeconds': run.startSeconds,
      'stopSequence': stop.sequence,
      'stationCode': stop.stationCode,
      'stationName': stationName,
      'scheduledSeconds': stop.scheduledSeconds,
      'actualSeconds': _nowSeconds,
      'deltaSeconds': delta,
    });
    final appUser = context.read<AuthProvider>().appUser;
    final line = schedule.lines.firstWhere((l) => l.id == run.lineId);

    await _confirmationRepo.confirmDeparture(
      runId: run.id!,
      stopSequence: stop.sequence,
      actualSeconds: _nowSeconds,
      deltaSeconds: delta,
      stationName: stationName,
      shiftId: shiftId,
      followingDeficitSeconds: followingDeficit,
    );
    if (!mounted) return;

    // Kalibracja uczy się WYŁĄCZNIE z ręcznych potwierdzeń — nigdy z auto,
    // inaczej system uczyłby się na własnych błędach.
    if (!auto && _calibrationModeActive) {
      _calibrationService.recordManualConfirmationSample();
      setState(() {});
    }

    // Ciągła nauka progów per model taboru (patrz AdaptiveMotionProfile) —
    // tak samo WYŁĄCZNIE z ręcznych potwierdzeń, niezależnie od tego czy
    // trwa właśnie jawna kalibracja. Musi się wydarzyć PRZED
    // _syncMotionDetection() niżej, zanim _motionService zostanie
    // zatrzymany/zrestartowany dla kolejnego przystanku i wyzeruje swoje
    // bufory szczytu. Tylko dla akcelerometru na osi ze znakiem — magnitude
    // nie ma kierunku, więc szczyt/podłoga szumu nie mają tu sensu (ta sama
    // granica co w MotionCalibrationService).
    if (!auto &&
        _autoDetectMethod == AutoDetectMethod.accelerometer &&
        _autoDetectAxis != MotionAxis.magnitude) {
      final peak = _motionService.recentPeak;
      final floor = _motionService.lastQuietFloorPeak;
      final trainNumber = context.read<ShiftProvider>().currentTrainNumber;
      if (peak != null &&
          floor != null &&
          trainNumber != null &&
          trainNumber.isNotEmpty) {
        unawaited(
          _fleetRepo
              .findTrainByNumber(trainNumber)
              .then((train) {
                if (train == null) return null;
                return _adaptiveMotionProfiles.recordSample(
                  train.modelGroup,
                  departurePeak: peak,
                  quietFloorPeak: floor,
                );
              })
              .catchError((_) {}),
        );
      }
    }

    // Jeśli to ręczne potwierdzenie tego samego przystanku, dla którego
    // wcześniej w tej sesji auto-wykrycie już strzeliło — oznacz je jako
    // poprawione (do wglądu administratora, patrz kafelek monitoringu).
    if (!auto) {
      final pendingDocId = _pendingAutoEventDocId.remove(stop.sequence);
      if (pendingDocId != null) {
        unawaited(
          _motionEventSync.markCorrected(pendingDocId).catchError((_) {}),
        );
        final runKey = _runKeyFor(line, run);
        if (runKey != null) {
          unawaited(_pendingEventStore.save(runKey, _pendingAutoEventDocId));
        }
      }
    }

    // Best-effort: zasila widok "Sytuacja ruchowa" na wszystkich urządzeniach.
    // Kurs jest identyfikowany naturalnym kluczem (nie lokalnym id z SQLite),
    // bo id różnią się między urządzeniami — patrz RunConfirmation.
    if (run.startSeconds != null && appUser != null) {
      unawaited(
        _runConfirmationSync
            .push(
              RunConfirmation(
                line: line.name,
                dayType: run.dayType,
                obiegNumber: run.obiegNumber,
                isNight: run.isNight,
                runStartSeconds: run.startSeconds!,
                stopSequence: stop.sequence,
                stationCode: stop.stationCode,
                stationName: stationName,
                confirmationDate: DepartureConfirmationRepository.todayKey(),
                actualSeconds: _nowSeconds,
                deltaSeconds: delta,
                reporterId: appUser.uid,
                reporterName: appUser.displayName,
              ),
            )
            .catchError((_) {}),
      );
    }

    // Best-effort: log zdarzenia auto-wykrycia do wglądu administratora
    // (patrz kafelek monitoringu auto-wykrywania), wyłącznie gdy to auto.
    if (auto && run.startSeconds != null && appUser != null) {
      final event = MotionDetectionEvent(
        method: _autoDetectMethod.name,
        line: line.name,
        dayType: run.dayType,
        obiegNumber: run.obiegNumber,
        isNight: run.isNight,
        runStartSeconds: run.startSeconds!,
        stopSequence: stop.sequence,
        stationCode: stop.stationCode,
        stationName: stationName,
        confirmationDate: DepartureConfirmationRepository.todayKey(),
        detectedAtSeconds: _nowSeconds,
        deltaSeconds: delta,
        reporterId: appUser.uid,
        reporterName: appUser.displayName,
        params: switch (_autoDetectMethod) {
          AutoDetectMethod.accelerometer => {
              'sensitivity': _autoDetectSensitivity,
              'axis': _autoDetectAxis.name,
              'axisInverted': _autoDetectAxisInverted,
              'quietTolerance': _autoDetectQuietTolerance,
              'quietDurationSeconds': _autoDetectQuietDurationSeconds,
              'minSustainedMotionSeconds':
                  _autoDetectMinSustainedMotionSeconds,
            },
          AutoDetectMethod.referenceTrace => {
              'axis': _autoDetectAxis.name,
              'axisInverted': _autoDetectAxisInverted,
              if (_activeReferenceProfile != null) ...{
                'source': 'recorded_profile',
                'legDurationSeconds': _activeReferenceProfile!.legDurationSeconds,
                'brakingZoneOnsetSeconds': _activeReferenceProfile!.brakingZoneOnsetSeconds,
              } else if (_activeKinematicEstimate != null) ...{
                'source': 'kinematic_estimate',
                'legDurationSeconds': _activeKinematicEstimate!.legDurationSeconds,
                'brakingZoneOnsetSeconds': _activeKinematicEstimate!.brakingZoneOnsetSeconds,
              },
            },
          AutoDetectMethod.ble => const {},
        },
      );
      _pendingAutoEventDocId[stop.sequence] = event.docId;
      final runKey = _runKeyFor(line, run);
      if (runKey != null) {
        unawaited(_pendingEventStore.save(runKey, _pendingAutoEventDocId));
      }
      unawaited(_motionEventSync.push(event).catchError((_) {}));
    }

    final confirmed = DepartureConfirmation(
      runId: run.id!,
      stopSequence: stop.sequence,
      confirmationDate: DepartureConfirmationRepository.todayKey(),
      actualSeconds: _nowSeconds,
      deltaSeconds: delta,
      stationName: stationName,
      shiftId: shiftId,
      followingDeficitSeconds: followingDeficit,
    );

    // Automatyczny wybór kolejnego przystanku w tym samym kursie, żeby
    // maszynista mógł od razu potwierdzić następny odjazd bez dodatkowego
    // szukania na liście. Jeśli to był ostatni przystanek kursu —
    // przechodzimy do pierwszego przystanku kolejnego kursu na tym obiegu.
    final nextStop = nextRealStop(run.stopTimes, stop.sequence);

    if (nextStop != null) {
      setState(() {
        _confirmations = {..._confirmations, stop.sequence: confirmed};
        _selectedStop = nextStop;
        _currentLegStartedAt = DateTime.now();
      });
    } else {
      final runs = schedule.runsForObieg;
      final runIndex = runs.indexWhere((r) => r.id == run.id);
      final nextRun = (runIndex != -1 && runIndex + 1 < runs.length)
          ? runs[runIndex + 1]
          : null;
      final nextRunFirstStop = nextRun?.stopTimes.firstWhere(
        (s) => s.scheduledSeconds != null,
        orElse: () => nextRun.stopTimes.first,
      );

      setState(() {
        if (nextRun != null) {
          _rawSelectedRun = nextRun;
          _selectedStop = nextRunFirstStop;
          _confirmations = {};
          _pendingAutoEventDocId = {};
          _notifiedRestrictionKeys.clear();
          // Zostaje null aż do ręcznego "Gotowy" (patrz
          // _confirmReadyAfterTerminusChange) — licznik odcinka dla metody
          // "profil wzorcowy" nie powinien liczyć czasu spędzonego na
          // zmianie kabiny/odstawieniu jako część jazdy.
          _currentLegStartedAt = null;
        } else {
          _confirmations = {..._confirmations, stop.sequence: confirmed};
          _selectedStop = null;
          _currentLegStartedAt = null;
        }
      });
      if (nextRun != null) {
        unawaited(_recomputeSelectedRun());
        _loadConfirmations(nextRun);
        unawaited(_restorePendingAutoEvents(line, nextRun));
        if (shiftId != null) {
          unawaited(_promptTerminusChange(shiftId: shiftId, run: nextRun));
        }
      }
    }
    // Potwierdzony odjazd przy aktywnej przerwie = maszynista wrócił i jedzie
    // (blokada puszcza dopiero 10 min przed ETA — patrz
    // _isBlockedByActiveBreak), więc przerwa jest skończona. Bez tego zapis w
    // ActiveBreakStore żył do ręcznego "Anuluj", a każde ponowne wejście na
    // zegar cofało wybór na przystanek powrotu z przerwy (patrz
    // _restoreActiveBreakIfAny).
    if (_activeBreak != null) {
      unawaited(_cancelActiveBreak());
    }
    _syncMotionDetection();
    _checkUpcomingRestriction();

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${auto ? "Auto-wykryto odjazd" : "Potwierdzono odjazd"} — ${_shortDeltaLabel(delta)}',
        ),
      ),
    );
  }

  /// Pyta o rodzaj zmiany kabiny na krańcu i blokuje potwierdzenie/
  /// auto-wykrywanie do ręcznego "Gotowy" (patrz
  /// _confirmReadyAfterTerminusChange, _isBlockedByTerminusChange) — wołane
  /// z _confirmDeparture zaraz po przeskoczeniu na pierwszy przystanek
  /// kolejnego kursu tego samego obiegu (czyli dokładnie w miejscu, gdzie
  /// kurs kończy się na krańcu linii). Celowo `unawaited` w miejscu
  /// wywołania — reszta potwierdzenia (SnackBar, pierwsze zbrojenie
  /// auto-wykrywania) ma zadziałać od razu, nie czekać, aż maszynista
  /// odpowie w tym dialogu; drugie wywołanie _syncMotionDetection tutaj
  /// (po wybraniu opcji) rozbraja to, co ewentualnie zdążyło się zazbroić w
  /// międzyczasie.
  Future<void> _promptTerminusChange({
    required String shiftId,
    required TrainRun run,
  }) async {
    if (!mounted) return;
    final option = await showDialog<TerminusChangeOption>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Zmiana kabiny na krańcu'),
        content: const Text(
          'Potwierdzenie odjazdu i auto-wykrywanie zostają zablokowane, dopóki sam nie '
          'potwierdzisz gotowości w drugiej kabinie/na peronie.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, TerminusChangeOption.cabOnly),
            child: const Text('Tylko zmiana kabiny'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, TerminusChangeOption.cabAndSiding),
            child: const Text('+ wjazd na inny tor'),
          ),
        ],
      ),
    );
    if (option == null || !mounted) return;

    final firstStop = run.stopTimes.firstWhere(
      (s) => s.scheduledSeconds != null,
      orElse: () => run.stopTimes.first,
    );
    final pending = PendingTerminusChange(
      shiftId: shiftId,
      lineId: run.lineId,
      dayType: run.dayType,
      obiegNumber: run.obiegNumber,
      runId: run.id,
      stopSequence: firstStop.sequence,
      option: option,
      startedAt: DateTime.now(),
    );
    setState(() => _pendingTerminusChange = pending);
    unawaited(_terminusChangeStore.save(pending));
    _syncMotionDetection();
  }

  /// Maszynista sam potwierdza gotowość po zmianie kabiny — jedyny sposób
  /// odblokowania (patrz doc-comment [_isBlockedByTerminusChange]). Dopiero
  /// tu (nie w chwili przyjazdu na kraniec) zaczyna się liczyć czas odcinka
  /// dla metody "profil wzorcowy".
  Future<void> _confirmReadyAfterTerminusChange() async {
    setState(() {
      _pendingTerminusChange = null;
      _currentLegStartedAt = DateTime.now();
    });
    await _terminusChangeStore.clear();
    _syncMotionDetection();
  }

  /// Ustawia linię, typ dnia i (jeśli podany) obieg z aktywnej służby — raz na
  /// każdą służbę, żeby maszynista potwierdzał odjazdy w kontekście tego, co
  /// faktycznie zadeklarował przy jej rozpoczęciu, a nie dowolnego rozkładu.
  Future<void> _applyShiftContext(Shift shift) async {
    final schedule = context.read<ScheduleProvider>();
    if (schedule.lines.isEmpty) await schedule.loadLines();
    if (!mounted) return;
    if (schedule.selectedLineId != shift.lineId) {
      await schedule.selectLine(shift.lineId);
    }
    if (!mounted) return;

    final lockedDayType = shift.dayTypeCode != null
        ? DayTypeCode.fromCode(shift.dayTypeCode!)
        : DayTypeCode.fromServiceDay(DateTime.now());
    if (schedule.selectedDayType != lockedDayType) {
      await schedule.selectDayType(lockedDayType);
    }
    if (!mounted) return;

    // Gdy płachta nie określiła obiegu z góry (shift.obiegNumber == null),
    // maszynista wybiera go sam ręcznie z pickera — ale to ustawia się w
    // ScheduleProvider, który (w przeciwieństwie do [_rawSelectedRun]) jest
    // globalny i PRZETRWAŁ z poprzedniej wizyty na tym ekranie. Dlatego jako
    // obieg do wznowienia bierzemy [shift.obiegNumber], a w jego braku to,
    // co zostało z ostatniej ręcznej selekcji.
    final obiegNumber = shift.obiegNumber ?? schedule.selectedObiegNumber;
    // Poza "obieg faktycznie inny niż w ScheduleProvider" trzeba to samo
    // wywołanie odpalić także wtedy, gdy [_rawSelectedRun] jest jeszcze
    // puste mimo że obieg już się zgadza — bo świeża instancja State (po
    // powrocie na ekran) zawsze zaczyna z [_rawSelectedRun] == null, nawet
    // gdy ScheduleProvider już ma poprawny obieg z poprzedniej wizyty. Bez
    // tego warunku powrót na zegar po krótkim wyjściu (ten sam obieg, więc
    // pierwszy warunek fałszywy) nigdy nie wywoływał [_onObiegSelected], a
    // więc i jego logiki wznowienia (patrz komentarz tam) — maszynista
    // musiał wybierać stację od nowa, mimo że kod do wznowienia istniał.
    if (obiegNumber != null &&
        (schedule.selectedObiegNumber != obiegNumber || _rawSelectedRun == null)) {
      await _onObiegSelected(schedule, obiegNumber);
    }
    if (!mounted) return;
    // Przerwa mogła przenieść maszynistę na obieg/kurs/przystanek inny niż
    // nominalny z płachty ustalony wyżej — jeśli dla tej służby jest
    // zapisana aktywna przerwa (patrz ActiveBreakStore — przetrwa restart
    // appki w trakcie 30–90-minutowej przerwy), nadpisuje ona to, co
    // wybrało standardowe wznowienie.
    await _restoreActiveBreakIfAny(schedule, shift);
    if (!mounted) return;
    // Wzajemnie wykluczające się w praktyce (nie da się być jednocześnie na
    // przerwie i w trakcie zmiany kabiny) — przerwa ma pierwszeństwo, jeśli
    // jakoś obie okazałyby się zapisane naraz.
    if (_activeBreak == null) {
      await _restorePendingTerminusChangeIfAny(schedule, shift);
    }
  }

  Future<void> _restoreActiveBreakIfAny(ScheduleProvider schedule, Shift shift) async {
    final saved = await _activeBreakStore.load(shift.id);
    if (saved == null || !mounted) return;
    // Zapis bez daty ważności to pułapka: czyszczony był wyłącznie ręcznym
    // "Anuluj przerwę", więc po normalnym powrocie z przerwy zostawał na
    // zawsze i każde kolejne wejście na zegar (nowa instancja State) cofało
    // wybór na przystanek powrotu z przerwy — nawet kilka stacji i godzin
    // później. Potwierdzenie odjazdu już go czyści (patrz _confirmDeparture);
    // to zabezpieczenie na wypadek, gdyby nie zdążyło (restart appki tuż po
    // powrocie): przerwa dawno po ETA nie ma prawa niczego przestawiać.
    final staleAfter = saved.eta?.add(const Duration(hours: 2));
    if (staleAfter != null && DateTime.now().isAfter(staleAfter)) {
      await _activeBreakStore.clear();
      return;
    }
    if (schedule.selectedLineId != saved.lineId) {
      await schedule.selectLine(saved.lineId);
    }
    if (!mounted) return;
    final savedDayType = DayTypeCode.fromCode(saved.dayType);
    if (schedule.selectedDayType != savedDayType) {
      await schedule.selectDayType(savedDayType);
    }
    if (!mounted) return;
    if (schedule.selectedObiegNumber != saved.obiegNumber) {
      await schedule.selectObieg(saved.obiegNumber);
    }
    if (!mounted) return;

    TrainRun? targetRun;
    for (final run in schedule.runsForObieg) {
      if (run.id == saved.runId) {
        targetRun = run;
        break;
      }
    }
    // Rozkład mógł się zmienić od czasu zapisania przerwy (reseed) i kurs
    // zniknął — nie zgadujemy, maszynista wybierze ręcznie jak zwykle.
    if (targetRun == null) return;
    StopTime? targetStop;
    for (final stop in targetRun.stopTimes) {
      if (stop.sequence == saved.stopSequence) {
        targetStop = stop;
        break;
      }
    }
    if (targetStop == null) return;

    setState(() {
      _rawSelectedRun = targetRun;
      _selectedStop = targetStop;
      _confirmations = {};
      _pendingAutoEventDocId = {};
      _notifiedRestrictionKeys.clear();
      _currentLegStartedAt = null;
      _activeBreak = saved;
    });
    unawaited(_recomputeSelectedRun());
    _loadConfirmations(targetRun);
    _syncMotionDetection();
    final runLines = schedule.lines.where((l) => l.id == targetRun!.lineId);
    if (runLines.isNotEmpty) {
      unawaited(_restorePendingAutoEvents(runLines.first, targetRun));
    }
  }

  /// Ten sam wzorzec co [_restoreActiveBreakIfAny] — restart appki w trakcie
  /// zmiany kabiny na krańcu (patrz PendingTerminusChangeStore) nie może
  /// cofać blokady do nominalnego stanu z płachty, bo maszynista może wtedy
  /// wciąż być w drugiej kabinie/na peronie.
  Future<void> _restorePendingTerminusChangeIfAny(ScheduleProvider schedule, Shift shift) async {
    final saved = await _terminusChangeStore.load(shift.id);
    if (saved == null || !mounted) return;
    if (schedule.selectedLineId != saved.lineId) {
      await schedule.selectLine(saved.lineId);
    }
    if (!mounted) return;
    final savedDayType = DayTypeCode.fromCode(saved.dayType);
    if (schedule.selectedDayType != savedDayType) {
      await schedule.selectDayType(savedDayType);
    }
    if (!mounted) return;
    if (schedule.selectedObiegNumber != saved.obiegNumber) {
      await schedule.selectObieg(saved.obiegNumber);
    }
    if (!mounted) return;

    TrainRun? targetRun;
    for (final run in schedule.runsForObieg) {
      if (run.id == saved.runId) {
        targetRun = run;
        break;
      }
    }
    // Rozkład mógł się zmienić od czasu zapisania (reseed) i kurs zniknął —
    // nie zgadujemy, po prostu porzucamy blokadę (i tak nie da się jej już
    // wiarygodnie do niczego przypiąć).
    if (targetRun == null) {
      await _terminusChangeStore.clear();
      return;
    }
    StopTime? targetStop;
    for (final stop in targetRun.stopTimes) {
      if (stop.sequence == saved.stopSequence) {
        targetStop = stop;
        break;
      }
    }
    if (targetStop == null) {
      await _terminusChangeStore.clear();
      return;
    }

    setState(() {
      _rawSelectedRun = targetRun;
      _selectedStop = targetStop;
      _confirmations = {};
      _pendingAutoEventDocId = {};
      _notifiedRestrictionKeys.clear();
      _currentLegStartedAt = null;
      _pendingTerminusChange = saved;
    });
    unawaited(_recomputeSelectedRun());
    _loadConfirmations(targetRun);
    _syncMotionDetection();
  }

  List<BreakOption> _breakOptionsForCurrentStop(MetroLine line) {
    final stop = _selectedStop;
    if (stop == null) return const [];
    return breakOptionsFor(line.name, stop.stationCode);
  }

  Future<void> _reportBreak(ScheduleProvider schedule, Shift shift, MetroLine line) async {
    final stop = _selectedStop;
    if (stop == null) return;
    final options = _breakOptionsForCurrentStop(line);
    if (options.isEmpty) return;
    final rare = isRareBreakStation(line.name, stop.stationCode);

    final chosen = await showModalBottomSheet<BreakOption>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Zgłoś przerwę', style: Theme.of(sheetContext).textTheme.titleMedium),
            ),
            if (rare)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text(
                  'Ta stacja rzadko bywa miejscem przerwy — upewnij się, że to na pewno tu.',
                  style: TextStyle(color: Colors.orange, fontSize: 12),
                ),
              ),
            for (final option in options)
              ListTile(
                title: Text(option.label),
                onTap: () => Navigator.pop(sheetContext, option),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    await _resolveAndConfirmBreak(schedule, shift, chosen);
  }

  Future<void> _resolveAndConfirmBreak(
    ScheduleProvider schedule,
    Shift shift,
    BreakOption option,
  ) async {
    final startRun = _rawSelectedRun;
    final startStop = _selectedStop;
    if (startRun == null || startStop == null || _breakBusy) return;
    setState(() => _breakBusy = true);
    final outcome = await _breakResumeService.resolve(
      lineId: startRun.lineId,
      dayType: schedule.selectedDayType.code,
      startRun: startRun,
      startStop: startStop,
      option: option,
      startedAt: DateTime.now(),
    );
    if (!mounted) return;
    setState(() => _breakBusy = false);

    switch (outcome) {
      case BreakResumeFailed(:final reasonLabel):
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Nie udało się wyliczyć powrotu'),
            content: Text(reasonLabel),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      case BreakResumeFound(:final result):
        if (!mounted) return;
        final stationName = schedule.stationName(result.stop.stationCode);
        final etaLabel = result.eta != null
            ? '${result.eta!.hour.toString().padLeft(2, '0')}:${result.eta!.minute.toString().padLeft(2, '0')}'
            : 'nieznany (po drodze zmiana obiegu)';
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Potwierdź przerwę'),
            content: Text(
              'Wracasz na $stationName o ok. $etaLabel, obieg ${result.run.obiegNumber}.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Anuluj'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Zgłoś'),
              ),
            ],
          ),
        );
        if (confirmed == true && mounted) {
          await _commitBreak(schedule, shift, result);
        }
    }
  }

  Future<void> _commitBreak(
    ScheduleProvider schedule,
    Shift shift,
    BreakResumeResult result,
  ) async {
    if (schedule.selectedObiegNumber != result.run.obiegNumber) {
      await schedule.selectObieg(result.run.obiegNumber);
    }
    if (!mounted) return;
    final activeBreak = ActiveBreak(
      shiftId: shift.id,
      lineId: result.run.lineId,
      dayType: schedule.selectedDayType.code,
      obiegNumber: result.run.obiegNumber,
      runId: result.run.id,
      stopSequence: result.stop.sequence,
      eta: result.eta,
      involvedObiegHandoff: result.involvedObiegHandoff,
    );
    setState(() {
      _rawSelectedRun = result.run;
      _selectedStop = result.stop;
      _confirmations = {};
      _pendingAutoEventDocId = {};
      _notifiedRestrictionKeys.clear();
      _currentLegStartedAt = null;
      _activeBreak = activeBreak;
      _breakReminderShownForWeb = false;
    });
    unawaited(_activeBreakStore.save(activeBreak));
    unawaited(_recomputeSelectedRun());
    _loadConfirmations(result.run);
    _syncMotionDetection();
    final runLines = schedule.lines.where((l) => l.id == result.run.lineId);
    if (runLines.isNotEmpty) {
      unawaited(_restorePendingAutoEvents(runLines.first, result.run));
    }
    await _scheduleBreakReminder();
  }

  static const _breakReminderNotificationId = 9401;

  Future<void> _cancelActiveBreak() async {
    setState(() => _activeBreak = null);
    await _activeBreakStore.clear();
    await AppNotificationService().cancelScheduled(_breakReminderNotificationId);
  }

  /// Prawdziwe zaplanowane powiadomienie na natywnych platformach (patrz
  /// AppNotificationService) — na webie no-op, tam sprawdzamy doraźnie w
  /// istniejącym tickerze co sekundę (patrz _checkWebBreakReminder), tak
  /// samo jak ShiftReminderScheduler radzi sobie z tym samym ograniczeniem.
  Future<void> _scheduleBreakReminder() async {
    final eta = _activeBreak?.eta;
    if (eta == null || kIsWeb) return;
    final remindAt = eta.subtract(const Duration(minutes: 10));
    if (!remindAt.isAfter(DateTime.now())) return;
    await AppNotificationService().scheduleAt(
      id: _breakReminderNotificationId,
      title: 'Zbliża się koniec przerwy',
      body: 'Wracasz na pociąg o ok. '
          '${eta.hour.toString().padLeft(2, '0')}:${eta.minute.toString().padLeft(2, '0')}',
      at: remindAt,
    );
  }

  void _checkWebBreakReminder() {
    if (!kIsWeb) return;
    final eta = _activeBreak?.eta;
    if (eta == null || _breakReminderShownForWeb) return;
    final remindAt = eta.subtract(const Duration(minutes: 10));
    final diff = DateTime.now().difference(remindAt);
    if (diff < Duration.zero || diff > const Duration(minutes: 3)) return;
    _breakReminderShownForWeb = true;
    unawaited(AppNotificationService().show(
      title: 'Zbliża się koniec przerwy',
      body: 'Wracasz na pociąg o ok. '
          '${eta.hour.toString().padLeft(2, '0')}:${eta.minute.toString().padLeft(2, '0')}',
    ));
  }

  @override
  Widget build(BuildContext context) {
    final schedule = context.watch<ScheduleProvider>();
    final appUser = context.watch<AuthProvider>().appUser;
    final canUseExperimental =
        appUser?.role == UserRole.administrator ||
        appUser?.isBetaTester == true;
    final activeShift = context.watch<ShiftProvider>().activeShift;

    if (activeShift == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Zegar punktualności')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.play_circle_outline,
                  size: 48,
                  color: Colors.grey,
                ),
                const SizedBox(height: 16),
                const Text(
                  'Żeby potwierdzać odjazdy, najpierw rozpocznij służbę.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const StartShiftScreen()),
                  ),
                  icon: const Icon(Icons.play_circle_fill),
                  label: const Text('Rozpocznij służbę'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_initializedForShiftId != activeShift.id) {
      _initializedForShiftId = activeShift.id;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _applyShiftContext(activeShift),
      );
      _subscribeToRestrictions(activeShift.lineName);
      _subscribeToClosures(activeShift.lineName);
    }

    // Gdy płachta z góry określiła linię, obieg I pociąg, pasek wyboru
    // (linia/typ dnia/obieg) i tak jest wtedy tylko zablokowanym podglądem
    // — nie wnosi nic ponad to, co maszynista już wie, więc zamiast go
    // pokazywać wyszarzony, po prostu go pomijamy.
    final hasFullRosterContext =
        (activeShift.obiegNumber?.isNotEmpty ?? false) &&
        (activeShift.trainNumber?.isNotEmpty ?? false);

    MetroLine? currentLine;
    final currentLineId = _rawSelectedRun?.lineId ?? activeShift.lineId;
    for (final l in schedule.lines) {
      if (l.id == currentLineId) {
        currentLine = l;
        break;
      }
    }
    final breakOptionsHere =
        currentLine != null ? _breakOptionsForCurrentStop(currentLine) : const <BreakOption>[];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Zegar punktualności'),
        actions: [
          if (_activeBreak != null)
            IconButton(
              icon: const Icon(Icons.free_breakfast),
              tooltip: 'Przerwa aktywna — dotknij, by anulować',
              color: Colors.orange,
              onPressed: () async {
                final cancel = await showDialog<bool>(
                  context: context,
                  builder: (dialogContext) => AlertDialog(
                    title: const Text('Anulować przerwę?'),
                    content: const Text(
                      'To tylko usunie przypomnienie i baner — kurs/przystanek, na który już '
                      'przeskoczono, zostają bez zmian.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext, false),
                        child: const Text('Nie'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(dialogContext, true),
                        child: const Text('Anuluj przerwę'),
                      ),
                    ],
                  ),
                );
                if (cancel == true) await _cancelActiveBreak();
              },
            )
          else if (breakOptionsHere.isNotEmpty && currentLine != null)
            IconButton(
              icon: const Icon(Icons.free_breakfast_outlined),
              tooltip: 'Zgłoś przerwę',
              onPressed: () => _reportBreak(schedule, activeShift, currentLine!),
            ),
        ],
      ),
      // Pasek kontekstu (5 kafelków stacji) i powiadomienia są NA STAŁE u
      // góry, poza przewijanym obszarem — mają być widoczne cały czas, a nie
      // znikać, gdy maszynista przewija w dół po liście przystanków. Reszta
      // (pickery, wybór kursu, panel auto-wykrywania — ten potrafi być
      // wysoki po rozwinięciu kalibracji — i sama lista przystanków) jest w
      // jednym wspólnym SingleChildScrollView poniżej, żeby dolna część
      // rozwiniętego panelu auto-wykrywania nigdy nie wychodziła poza
      // widoczny obszar.
      body: Column(
        children: [
          if (_selectedRun != null && _selectedStop != null)
            _buildContextStrip(_selectedRun!.stopTimes, schedule),
          if (_activeBreak != null) _buildActiveBreakBanner(),
          if (_pendingTerminusChange != null) _buildPendingTerminusChangeBanner(),
          if (_isAtTerminusDeparture) _buildFollowingDeficitInput(),
          if (_isHeldByClosure)
            _buildHeldByClosureNotice()
          else if (_isRouteTruncated)
            _buildRouteTruncatedNotice(schedule)
          else if (_isInReferenceBrakingZone)
            _buildBrakingZoneNotice(),
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  if (!hasFullRosterContext) _buildPickers(schedule, locked: true),
                  if (schedule.runsForObieg.length > 1) _buildRunPicker(schedule),
                  if (canUseExperimental) _buildAutoDetectPanel(),
                  if (_selectedRun == null)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(child: Text('Wybierz linię, typ dnia i obieg')),
                    )
                  else
                    _buildStopList(_selectedRun!.stopTimes, schedule),
                ],
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(child: _buildClockPanel()),
    );
  }

  Widget _buildPickers(ScheduleProvider schedule, {required bool locked}) {
    const lockedHelperText = 'Ustawiona przy rozpoczęciu służby';
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  decoration: InputDecoration(
                    labelText: 'Linia',
                    helperText: locked ? lockedHelperText : null,
                  ),
                  initialValue: schedule.selectedLineId,
                  items: schedule.lines
                      .map(
                        (l) =>
                            DropdownMenuItem(value: l.id, child: Text(l.name)),
                      )
                      .toList(),
                  onChanged: locked
                      ? null
                      : (lineId) async {
                          if (lineId == null) return;
                          await schedule.selectLine(lineId);
                          setState(() {
                            _rawSelectedRun = null;
                            _selectedRun = null;
                            _selectedStop = null;
                            _confirmations = {};
                            _pendingAutoEventDocId = {};
                            _notifiedRestrictionKeys.clear();
                            _currentLegStartedAt = null;
                          });
                          _syncMotionDetection();
                        },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<DayType>(
                  decoration: InputDecoration(
                    labelText: 'Typ dnia',
                    helperText: locked ? lockedHelperText : null,
                  ),
                  initialValue: schedule.selectedDayType,
                  isExpanded: true,
                  items: DayType.values
                      .map(
                        (d) => DropdownMenuItem(
                          value: d,
                          child: Text(d.label, overflow: TextOverflow.ellipsis),
                        ),
                      )
                      .toList(),
                  onChanged: locked
                      ? null
                      : (dayType) async {
                          if (dayType == null) return;
                          await schedule.selectDayType(dayType);
                          setState(() {
                            _rawSelectedRun = null;
                            _selectedRun = null;
                            _selectedStop = null;
                            _confirmations = {};
                            _pendingAutoEventDocId = {};
                            _notifiedRestrictionKeys.clear();
                            _currentLegStartedAt = null;
                          });
                          _syncMotionDetection();
                        },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Builder(
            builder: (context) {
              // Obieg blokujemy tylko, gdy służba faktycznie go określiła
              // (dotyczy maszynisty) — instruktor/administrator zaczynający
              // służbę bez obiegu musi wciąż móc go tu wybrać ręcznie, inaczej
              // ekran byłby zablokowany bez możliwości wyboru czegokolwiek.
              final obiegLocked =
                  locked && schedule.selectedObiegNumber != null;
              return DropdownButtonFormField<String>(
                decoration: InputDecoration(
                  labelText: 'Obieg',
                  helperText: obiegLocked ? lockedHelperText : null,
                ),
                initialValue: schedule.selectedObiegNumber,
                items: schedule.obiegNumbers
                    .map(
                      (o) => DropdownMenuItem(
                        value: o.obiegNumber,
                        child: Text(_obiegLabel(o.obiegNumber, o.hasNight)),
                      ),
                    )
                    .toList(),
                onChanged: (obiegLocked || schedule.selectedLineId == null)
                    ? null
                    : (obiegNumber) {
                        if (obiegNumber != null) {
                          _onObiegSelected(schedule, obiegNumber);
                        }
                      },
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildRunPicker(ScheduleProvider schedule) {
    return SizedBox(
      height: 48,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: schedule.runsForObieg.length,
        itemBuilder: (context, index) {
          final run = schedule.runsForObieg[index];
          final isSelected = run == _rawSelectedRun;
          final startLabel = run.stopTimes
              .firstWhere(
                (s) => s.scheduledSeconds != null,
                orElse: () => run.stopTimes.first,
              )
              .scheduledLabel;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text('${startLabel ?? '?'}${run.isNight ? ' 🌙' : ''}'),
              selected: isSelected,
              onSelected: (_) {
                setState(() {
                  _rawSelectedRun = run;
                  _selectedStop = null;
                  _confirmations = {};
                  _pendingAutoEventDocId = {};
                  _notifiedRestrictionKeys.clear();
                  _currentLegStartedAt = null;
                });
                unawaited(_recomputeSelectedRun());
                _syncMotionDetection();
                _loadConfirmations(run);
                final runLines = schedule.lines.where(
                  (l) => l.id == run.lineId,
                );
                if (runLines.isNotEmpty) {
                  unawaited(_restorePendingAutoEvents(runLines.first, run));
                }
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildAutoDetectPanel() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.deepPurple.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Row(
          children: [
            const Icon(Icons.science, size: 18, color: Colors.deepPurple),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Auto-wykrywanie odjazdu (eksperymentalne, beta)',
                style: TextStyle(fontSize: 13),
              ),
            ),
            if (_autoDetectEnabled &&
                (_motionService.isActive || _beaconService.isActive))
              const Icon(Icons.sensors, size: 16, color: Colors.green),
          ],
        ),
        children: [
          SwitchListTile(
            dense: true,
            title: const Text('Włącz auto-wykrywanie na tym urządzeniu'),
            value: _autoDetectEnabled,
            onChanged: (value) async {
              if (value &&
                  (_autoDetectMethod == AutoDetectMethod.accelerometer ||
                      _autoDetectMethod == AutoDetectMethod.referenceTrace)) {
                final granted = await _motionPermission.requestIfNeeded();
                if (!granted) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Brak zgody na dostęp do czujnika ruchu w przeglądarce',
                        ),
                      ),
                    );
                  }
                  return;
                }
              }
              if (value && _autoDetectMethod == AutoDetectMethod.ble) {
                final granted = await _beaconPermission.requestIfNeeded();
                if (!granted) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Brak zgody na Bluetooth')),
                    );
                  }
                  return;
                }
              }
              await _motionSettings.setEnabled(value);
              setState(() => _autoDetectEnabled = value);
              _syncMotionDetection();
            },
          ),
          if (_autoDetectEnabled) ...[
            ListTile(
              dense: true,
              title: const Text('Metoda auto-wykrywania'),
              subtitle: SegmentedButton<AutoDetectMethod>(
                segments: [
                  const ButtonSegment(
                    value: AutoDetectMethod.accelerometer,
                    label: Text('Akcelerometr'),
                    icon: Icon(Icons.vibration, size: 16),
                  ),
                  ButtonSegment(
                    value: AutoDetectMethod.ble,
                    label: const Text('Beacon BLE'),
                    icon: const Icon(Icons.bluetooth, size: 16),
                    enabled: !kIsWeb,
                  ),
                  const ButtonSegment(
                    value: AutoDetectMethod.referenceTrace,
                    label: Text('Profil wzorcowy'),
                    icon: Icon(Icons.route, size: 16),
                  ),
                ],
                selected: {_autoDetectMethod},
                onSelectionChanged: (selection) async {
                  final method = selection.first;
                  if (method == AutoDetectMethod.ble) {
                    final granted = await _beaconPermission.requestIfNeeded();
                    if (!granted) {
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Brak zgody na Bluetooth'),
                          ),
                        );
                      }
                      return;
                    }
                  }
                  await _autoDetectMethodService.setMethod(method);
                  setState(() => _autoDetectMethod = method);
                  _syncMotionDetection();
                },
              ),
            ),
            if (_autoDetectMethod == AutoDetectMethod.ble) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Text(
                  _beaconStatusMessage ??
                      (_beaconService.isActive
                          ? 'Nasłuchuję zarejestrowanego beacona dla tej stacji/kierunku.'
                          : 'Wybierz przystanek, żeby rozpocząć nasłuch.'),
                  style: TextStyle(
                    fontSize: 11,
                    color: _beaconStatusMessage != null
                        ? Colors.orange
                        : Colors.grey,
                  ),
                ),
              ),
            ] else ...[
              if (_motionStatusMessage != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                    _motionStatusMessage!,
                    style: const TextStyle(fontSize: 11, color: Colors.orange),
                  ),
                ),
              if (_autoDetectMethod == AutoDetectMethod.referenceTrace)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                    _referenceTraceStatusMessage ??
                        (_activeReferenceProfile != null
                            ? 'Profil aktywny: ${_activeReferenceProfile!.fromStationCode}→'
                                '${_activeReferenceProfile!.toStationCode}, ~'
                                '${_activeReferenceProfile!.legDurationSeconds}s'
                            : 'Wybierz przystanek, żeby sprawdzić dostępny profil.'),
                    style: TextStyle(
                      fontSize: 11,
                      color: _referenceTraceStatusMessage != null ? Colors.orange : Colors.grey,
                    ),
                  ),
                ),
              ListTile(
                dense: true,
                title: Text(
                  'Czułość: ${_autoDetectSensitivity.toStringAsFixed(2)} m/s²',
                ),
                subtitle: Slider(
                  min: MotionSettingsService.minSensitivity,
                  max: MotionSettingsService.maxSensitivity,
                  divisions: 15,
                  value: _autoDetectSensitivity,
                  label: _autoDetectSensitivity.toStringAsFixed(2),
                  onChanged: (value) =>
                      setState(() => _autoDetectSensitivity = value),
                  onChangeEnd: (value) async {
                    await _motionSettings.setSensitivity(value);
                    _syncMotionDetection();
                  },
                ),
              ),
              ListTile(
                dense: true,
                title: Text(
                  'Tolerancja bezruchu: ±${_autoDetectQuietTolerance.toStringAsFixed(2)} m/s²',
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Pasmo wokół zera liczone jako postój — czujnik nigdy nie '
                      'pokaże dokładnie 0, a hamowanie/szarpnięcie nie powinno '
                      'liczyć się jako bezruch.',
                      style: TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                    Slider(
                      min: MotionSettingsService.minQuietTolerance,
                      max: MotionSettingsService.maxQuietTolerance,
                      divisions: 25,
                      value: _autoDetectQuietTolerance,
                      label: _autoDetectQuietTolerance.toStringAsFixed(2),
                      onChanged: (value) =>
                          setState(() => _autoDetectQuietTolerance = value),
                      onChangeEnd: (value) async {
                        await _motionSettings.setQuietTolerance(value);
                        _syncMotionDetection();
                      },
                    ),
                  ],
                ),
              ),
              ListTile(
                dense: true,
                title: Text(
                  'Wymagany bezruch przed uzbrojeniem: '
                  '${_autoDetectQuietDurationSeconds.toStringAsFixed(1)} s',
                ),
                subtitle: Slider(
                  min: MotionSettingsService.minQuietDurationSeconds,
                  max: MotionSettingsService.maxQuietDurationSeconds,
                  divisions: 8,
                  value: _autoDetectQuietDurationSeconds,
                  label: '${_autoDetectQuietDurationSeconds.toStringAsFixed(1)} s',
                  onChanged: (value) => setState(
                    () => _autoDetectQuietDurationSeconds = value,
                  ),
                  onChangeEnd: (value) async {
                    await _motionSettings.setQuietDurationSeconds(value);
                    _syncMotionDetection();
                  },
                ),
              ),
              ListTile(
                dense: true,
                title: Text(
                  'Wymagany czas nieprzerwanego ruchu: '
                  '${_autoDetectMinSustainedMotionSeconds.toStringAsFixed(1)} s',
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Chroni przed krótkim mechanicznym wstrząsem (np. '
                      'zamknięciem drzwi) branym za odjazd — prawdziwe '
                      'ruszenie musi utrzymać się nieprzerwanie przez ten czas.',
                      style: TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                    Slider(
                      min: MotionSettingsService.minMinSustainedMotionSeconds,
                      max: MotionSettingsService.maxMinSustainedMotionSeconds,
                      divisions: 14,
                      value: _autoDetectMinSustainedMotionSeconds,
                      label:
                          '${_autoDetectMinSustainedMotionSeconds.toStringAsFixed(1)} s',
                      onChanged: (value) => setState(
                        () => _autoDetectMinSustainedMotionSeconds = value,
                      ),
                      onChangeEnd: (value) async {
                        await _motionSettings.setMinSustainedMotionSeconds(
                          value,
                        );
                        _syncMotionDetection();
                      },
                    ),
                  ],
                ),
              ),
              ListTile(
                dense: true,
                title: Text(
                  'Blokada nieplanowanego postoju: '
                  '${(_autoDetectMinArmDelayFraction * 100).round()}% czasu przejazdu szlaku',
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Wykrywanie nie uzbroi się, dopóki od ostatniego odjazdu '
                      'nie minie ta część oczekiwanego czasu przejazdu — chroni '
                      'przed nieplanowanym postojem tuż po odjeździe (np. '
                      'sygnałowym w tunelu).',
                      style: TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                    Slider(
                      min: MotionSettingsService.minMinArmDelayFraction,
                      max: MotionSettingsService.maxMinArmDelayFraction,
                      divisions: 16,
                      value: _autoDetectMinArmDelayFraction,
                      label: '${(_autoDetectMinArmDelayFraction * 100).round()}%',
                      onChanged: (value) => setState(
                        () => _autoDetectMinArmDelayFraction = value,
                      ),
                      onChangeEnd: (value) async {
                        await _motionSettings.setMinArmDelayFraction(value);
                        _syncMotionDetection();
                      },
                    ),
                  ],
                ),
              ),
              ListTile(
                dense: true,
                title: const Text('Oś odniesienia'),
                subtitle: DropdownButton<MotionAxis>(
                  isExpanded: true,
                  value: _autoDetectAxis,
                  items: MotionAxis.values
                      .map(
                        (a) => DropdownMenuItem(value: a, child: Text(a.label)),
                      )
                      .toList(),
                  onChanged: (axis) async {
                    if (axis == null) return;
                    if (_calibrationModeActive) {
                      _calibrationService.stop();
                      _calibrationService.reset();
                      _calibrationModeActive = false;
                    }
                    setState(() => _autoDetectAxis = axis);
                    await _motionSettings.setAxis(axis);
                    _syncMotionDetection();
                  },
                ),
              ),
              if (_autoDetectAxis == MotionAxis.magnitude)
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                    'Orientacyjna prędkość: wybierz konkretną oś odniesienia powyżej '
                    '(nie "dowolny kierunek"), żeby zobaczyć ją przy zegarze poniżej.',
                    style: TextStyle(fontSize: 11, color: Colors.orange),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Text(
                  'Funkcja testowa: wymaga telefonu nieruchomo zamocowanego w kabinie. '
                  'Tryb "dowolny kierunek" reaguje jednakowo na ruszenie i hamowanie — '
                  'żeby system wykrywał TYLKO ruszenie, wybierz konkretną oś i skalibruj '
                  'próg poniżej. Przycisk "Potwierdź odjazd" działa zawsze jako pewny '
                  'wariant.',
                  style: TextStyle(
                    fontSize: 11,
                    color: _autoDetectAxis == MotionAxis.magnitude
                        ? Colors.orange
                        : Colors.grey,
                    fontWeight: _autoDetectAxis == MotionAxis.magnitude
                        ? FontWeight.bold
                        : FontWeight.normal,
                  ),
                ),
              ),
              _buildCalibrationSection(),
            ],
          ],
        ],
      ),
    );
  }

  /// Kalibracja progu z 3 prawdziwych, RĘCZNIE potwierdzonych odjazdów — patrz
  /// MotionCalibrationService. Wymaga wybranej konkretnej osi, bo "dowolny
  /// kierunek" nie ma znaku (nie da się progować tylko na przyspieszanie).
  Widget _buildCalibrationSection() {
    if (_autoDetectAxis == MotionAxis.magnitude) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Text(
          'Kalibracja: wybierz konkretną oś odniesienia powyżej (nie "dowolny '
          'kierunek"), żeby móc skalibrować próg z prawdziwych odjazdów.',
          style: TextStyle(fontSize: 11, color: Colors.orange),
        ),
      );
    }

    if (!_calibrationModeActive) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: OutlinedButton.icon(
          onPressed: () async {
            final granted = await _motionPermission.requestIfNeeded();
            if (!granted) {
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Brak zgody na dostęp do czujnika ruchu w przeglądarce',
                    ),
                  ),
                );
              }
              return;
            }
            _calibrationService.reset();
            _calibrationService.start(_autoDetectAxis);
            setState(() => _calibrationModeActive = true);
            _syncMotionDetection();
          },
          icon: const Icon(Icons.tune, size: 18),
          label: const Text('Rozpocznij kalibrację (3 prawdziwe odjazdy)'),
        ),
      );
    }

    final suggestion = _calibrationService.suggestion;
    final inconsistent = _calibrationService.hasInconsistentSigns;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.deepPurple.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Kalibracja w toku — próbka ${_calibrationService.samples.length}/3',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
          ),
          const SizedBox(height: 4),
          const Text(
            'Naciśnij zwykłe "Potwierdź odjazd" w momencie ruszenia, przy 3 różnych '
            'prawdziwych odjazdach.',
            style: TextStyle(fontSize: 11, color: Colors.grey),
          ),
          if (inconsistent) ...[
            const SizedBox(height: 8),
            const Text(
              'Próbki niespójne (raz dodatnia, raz ujemna wartość) — prawdopodobnie '
              'przypadkowy ruch telefonu przy jednym z potwierdzeń. Zresetuj i spróbuj '
              'ponownie.',
              style: TextStyle(fontSize: 11, color: Colors.red),
            ),
            const SizedBox(height: 6),
            OutlinedButton(
              onPressed: () => setState(() => _calibrationService.reset()),
              child: const Text('Zresetuj próbki'),
            ),
          ] else if (suggestion != null) ...[
            const SizedBox(height: 8),
            Text(
              'Sugerowany próg: ${suggestion.sensitivity.toStringAsFixed(2)} m/s²'
              '${suggestion.axisInverted ? ' (odwrócona oś)' : ''}',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: () async {
                    await _motionSettings.setSensitivity(
                      suggestion.sensitivity,
                    );
                    await _motionSettings.setAxisInverted(
                      suggestion.axisInverted,
                    );
                    _calibrationService.stop();
                    _calibrationService.reset();
                    setState(() {
                      _autoDetectSensitivity = suggestion.sensitivity;
                      _autoDetectAxisInverted = suggestion.axisInverted;
                      _calibrationModeActive = false;
                    });
                    _syncMotionDetection();
                  },
                  child: const Text('Zastosuj'),
                ),
                OutlinedButton(
                  onPressed: () => setState(() => _calibrationService.reset()),
                  child: const Text('Odrzuć i powtórz'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 6),
          TextButton(
            onPressed: () {
              _calibrationService.stop();
              _calibrationService.reset();
              setState(() => _calibrationModeActive = false);
              _syncMotionDetection();
            },
            child: const Text('Przerwij kalibrację'),
          ),
        ],
      ),
    );
  }

  /// Opcjonalne pole widoczne wyłącznie przy odjeździe z pierwszego
  /// przystanku kursu w dzień (patrz _isAtTerminusDeparture) — maszynista
  /// wpisuje tu dług/nadwyżkę wg następstwa odczytaną z ekranu stacyjnego
  /// (apka nie ma innego dostępu do tej informacji). Celowo NIE wewnątrz
  /// _buildClockPanel: cały ten baner jest jednym wielkim InkWell
  /// potwierdzającym odjazd po dotknięciu, więc pole tekstowe tam w środku
  /// przechwytywałoby dotknięcia jako przedwczesne potwierdzenie.
  Widget _buildFollowingDeficitInput() {
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            const Icon(Icons.timer_outlined, size: 20, color: Colors.grey),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                key: ValueKey('following-deficit-${_selectedRun?.id}'),
                onChanged: (v) => _followingDeficitInput = v,
                decoration: const InputDecoration(
                  labelText: 'Dług wg następstwa (opcjonalnie)',
                  hintText: 'np. +1:00 lub -0:30, z ekranu stacyjnego',
                  isDense: true,
                  border: InputBorder.none,
                ),
                keyboardType: const TextInputType.numberWithOptions(signed: true),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const _contextLabels = [
    'Poprzednia stacja',
    'Aktualna stacja',
    'Następna stacja',
    'Jeszcze następna',
    'Jeszcze następna',
  ];

  Widget _buildContextStrip(List<StopTime> stops, ScheduleProvider schedule) {
    final selected = _selectedStop!;
    final currentIndex = stops.indexWhere(
      (s) => s.sequence == selected.sequence,
    );
    if (currentIndex == -1) return const SizedBox.shrink();

    // Okno 5 stacji: 1 poprzednia, aktualna, 3 kolejne.
    final windowStart = currentIndex - 1;

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      color: Theme.of(
        context,
      ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
      child: Row(
        children: List.generate(5, (i) {
          final stopIndex = windowStart + i;
          final isCurrent = i == 1;
          if (stopIndex < 0 || stopIndex >= stops.length) {
            return const Expanded(child: SizedBox());
          }
          final stop = stops[stopIndex];
          return Expanded(
            child: GestureDetector(
              onTap: stop.scheduledSeconds != null
                  ? () => _selectStop(stop)
                  : null,
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 2),
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                decoration: BoxDecoration(
                  color: isCurrent
                      ? Theme.of(
                          context,
                        ).colorScheme.primary.withValues(alpha: 0.25)
                      : null,
                  borderRadius: BorderRadius.circular(8),
                  border: isCurrent
                      ? Border.all(
                          color: Theme.of(context).colorScheme.primary,
                          width: 1.5,
                        )
                      : null,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _contextLabels[i],
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 10, color: Colors.grey),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      schedule.stationName(stop.stationCode),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: isCurrent ? 13 : 12,
                        fontWeight: isCurrent
                            ? FontWeight.bold
                            : FontWeight.normal,
                      ),
                    ),
                    if (stop.scheduledLabel != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        stop.scheduledLabel!,
                        style: TextStyle(
                          fontSize: 11,
                          fontStyle: stop.estimated
                              ? FontStyle.italic
                              : FontStyle.normal,
                          color: stop.estimated ? Colors.grey : null,
                        ),
                      ),
                    ],
                    if (_confirmations[stop.sequence] != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        '✓ ${_shortDeltaLabel(_confirmations[stop.sequence]!.deltaSeconds)}',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: _colorForDelta(
                            _confirmations[stop.sequence]!.deltaSeconds,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  /// Baner "STÓJ" gdy [_isHeldByClosure] — skład zastało zamknięcie już w
  /// trakcie jazdy przez zamknięty odcinek, więc zamiast skracać trasę
  /// (patrz _buildRouteTruncatedNotice) trzeba stać w miejscu do jego
  /// zakończenia. Auto-wykrywanie i ręczne potwierdzenie odjazdu są w tym
  /// czasie zablokowane (patrz _applyAutoDetectMethod / _buildClockPanel).
  Widget _buildHeldByClosureNotice() {
    final closuresLabel = _activeClosures
        .map((c) => '${c.fromStationCode}–${c.toStationCode}')
        .join(', ');
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.red, width: 2),
      ),
      child: Row(
        children: [
          const Icon(Icons.dangerous, color: Colors.red, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'STÓJ — nie ruszaj',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Colors.red,
                  ),
                ),
                Text(
                  'Skład jest na zamkniętym odcinku ($closuresLabel) — czekaj '
                  'na wznowienie ruchu na tym odcinku.',
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Krótka informacja pod paskiem kontekstu, gdy [_isRouteTruncated] — żeby
  /// maszynista wiedział, że lista przystanków kończy się wcześniej z powodu
  /// zamkniętego odcinka, a nie błędu rozkładu.
  Widget _buildRouteTruncatedNotice(ScheduleProvider schedule) {
    final lastStop = _selectedRun!.stopTimes.isEmpty
        ? null
        : _selectedRun!.stopTimes.last;
    final lastStopName = lastStop == null
        ? '?'
        : schedule.stationName(lastStop.stationCode);
    final closuresLabel = _activeClosures
        .map((c) => '${c.fromStationCode}–${c.toStationCode}')
        .join(', ');
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.red),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber, color: Colors.red, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Kurs skrócony do $lastStopName — zamknięty odcinek $closuresLabel',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  /// Informacyjny baner, gdy [_isInReferenceBrakingZone] — czysto orientacyjny
  /// (nie blokuje niczego, w przeciwieństwie do _buildHeldByClosureNotice),
  /// pokazuje że wg profilu wzorcowego dla tego odcinka spodziewane jest już
  /// hamowanie/zbliżanie się do następnej stacji.
  Widget _buildBrakingZoneNotice() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.amber),
      ),
      child: const Row(
        children: [
          Icon(Icons.speed, color: Colors.amber, size: 18),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Strefa hamowania — wg profilu wzorcowego zbliżasz się do następnej stacji',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  /// Widoczny cały czas, gdy trwa przerwa — [_now] (ticker sekundowy
  /// ekranu, patrz initState) sam odświeża odliczanie bez osobnego timera.
  /// Główny kanał przypomnienia niezależny od platformy (patrz
  /// _scheduleBreakReminder / _checkWebBreakReminder — prawdziwe
  /// powiadomienie w tle działa tylko na natywnych platformach).
  Widget _buildActiveBreakBanner() {
    final eta = _activeBreak?.eta;
    String label;
    if (eta == null) {
      label = 'Przerwa — dokładny czas powrotu nieznany (po drodze zmiana obiegu). '
          'Potwierdzenie odjazdu zablokowane do ręcznego anulowania przerwy.';
    } else {
      final remaining = eta.difference(_now);
      final etaLabel =
          '${eta.hour.toString().padLeft(2, '0')}:${eta.minute.toString().padLeft(2, '0')}';
      if (_isBlockedByActiveBreak) {
        final h = remaining.inHours;
        final m = remaining.inMinutes % 60;
        final remainingLabel = h > 0 ? '${h}h ${m}min' : '${m}min';
        label = 'Przerwa do ok. $etaLabel (jeszcze $remainingLabel) — '
            'potwierdzenie odjazdu odblokuje się 10 min wcześniej';
      } else if (remaining.isNegative) {
        label = 'Przerwa — pociąg powinien już tu być (ok. $etaLabel). Możesz potwierdzić odjazd.';
      } else {
        label = 'Przerwa — możesz już potwierdzić odjazd, jeśli wróciłeś wcześniej '
            '(przewidywany powrót ok. $etaLabel)';
      }
    }
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.orange),
      ),
      child: Row(
        children: [
          const Icon(Icons.free_breakfast, color: Colors.orange, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPendingTerminusChangeBanner() {
    final pending = _pendingTerminusChange!;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.orange),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.compare_arrows, color: Colors.orange, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${pending.option.label} — potwierdzenie odjazdu i auto-wykrywanie '
                  'zablokowane, dopóki nie potwierdzisz gotowości',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _confirmReadyAfterTerminusChange,
              icon: const Icon(Icons.check_circle_outline),
              label: const Text('Gotowy — jestem w drugiej kabinie/na peronie'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStopList(List<StopTime> stops, ScheduleProvider schedule) {
    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: stops.length,
      itemBuilder: (context, index) {
        final stop = stops[index];
        final isSelected =
            _selectedStop?.id == stop.id &&
            _selectedStop?.sequence == stop.sequence;
        final hasTime = stop.scheduledSeconds != null;
        final confirmation = _confirmations[stop.sequence];
        return ListTile(
          selected: isSelected,
          enabled: hasTime,
          leading: CircleAvatar(child: Text('${stop.sequence}')),
          title: Text(schedule.stationName(stop.stationCode)),
          subtitle: stop.note != null ? Text(stop.note!) : null,
          trailing: hasTime
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      stop.scheduledLabel!,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontStyle: stop.estimated
                            ? FontStyle.italic
                            : FontStyle.normal,
                        color: stop.estimated ? Colors.grey : null,
                      ),
                    ),
                    if (confirmation != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        '✓ ${_shortDeltaLabel(confirmation.deltaSeconds)}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: _colorForDelta(confirmation.deltaSeconds),
                        ),
                      ),
                    ],
                  ],
                )
              : null,
          onTap: hasTime ? () => _selectStop(stop) : null,
        );
      },
    );
  }

  /// Strona drzwi na poprzednim (w kolejności kursu) realnym przystanku —
  /// do wykrycia zmiany strony względem [_selectedStop] (patrz
  /// [_buildClockPanel]). Null gdy to pierwszy przystanek kursu albo linia
  /// nie ma ustalonej strony drzwi (patrz [doorSideForStation]).
  DoorSide? _previousDoorSide() {
    final run = _selectedRun;
    final stop = _selectedStop;
    if (run == null || stop == null) return null;
    final stops = run.stopTimes;
    final currentIndex = stops.indexWhere((s) => s.sequence == stop.sequence);
    if (currentIndex == -1) return null;
    for (var i = currentIndex - 1; i >= 0; i--) {
      if (stops[i].scheduledSeconds == null) continue;
      return doorSideForStation(stops[i].stationCode);
    }
    return null;
  }

  /// Zielony = strona, która się otworzy na tym przystanku — ten sam
  /// kolor co "nowa strona" w [_doorSideChangeBar], żeby konwencja koloru
  /// była spójna w całym panelu.
  Widget _doorSideIndicator(DoorSide side) {
    final color = Colors.green.shade600;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.sensor_door, size: 22, color: color),
        const SizedBox(height: 2),
        Text(
          side == DoorSide.left ? 'LEWA' : 'PRAWA',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
        Text(
          'drzwi',
          style: TextStyle(fontSize: 9, color: color),
        ),
      ],
    );
  }

  /// Cienki, animowany pasek: szary blok to strona drzwi na TEJ stacji
  /// ([from]), zielony to strona na NASTĘPNEJ ([to]) — te same kolory co
  /// [_doorSideIndicator], żeby konwencja "zielone = otwiera się" była
  /// spójna. Strzałki między blokami "płyną" w stronę zielonego, czyli w
  /// kierunku, w który drzwi się przesuwają.
  Widget _doorSideChangeBar(DoorSide from, DoorSide to) {
    final flowsRight = to == DoorSide.right;
    final grayColor = Colors.grey.shade600;
    final greenColor = Colors.green.shade600;
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        height: 22,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Row(
              children: [
                Expanded(
                  child: Container(color: flowsRight ? grayColor : greenColor),
                ),
                Expanded(
                  child: Container(color: flowsRight ? greenColor : grayColor),
                ),
              ],
            ),
            AnimatedBuilder(
              animation: _doorChangeAnimController,
              builder: (context, _) => CustomPaint(
                painter: _FlowingArrowsPainter(
                  progress: _doorChangeAnimController.value,
                  pointRight: flowsRight,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildClockPanel() {
    final delta = _deltaSeconds;
    final color = _colorForDelta(delta);
    final label = _labelForDelta(delta);
    final doorSide = _selectedStop != null
        ? doorSideForStation(_selectedStop!.stationCode)
        : null;
    final previousDoorSide = _previousDoorSide();
    final doorSideChanged =
        doorSide != null &&
        previousDoorSide != null &&
        doorSide != previousDoorSide;
    // Cały baner (nie tylko przycisk w środku) potwierdza odjazd po
    // dotknięciu — więcej powierzchni trafienia w ruszającej się kabinie niż
    // sam przycisk. Material+InkWell zamiast GestureDetector, żeby dotknięcie
    // dawało też widoczny efekt (ripple) na kolorowym tle banera.
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap:
            _selectedStop != null &&
                !_isHeldByClosure &&
                !_isBlockedByActiveBreak &&
                !_isBlockedByTerminusChange
            ? _confirmDeparture
            : null,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.15),
            border: Border(top: BorderSide(color: color, width: 2)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Wykorzystujemy puste marginesy po bokach wyśrodkowanej treści
              // zegara, żeby pokazać stronę otwarcia drzwi na aktualnym
              // przystanku (patrz doorSideForStation) — na razie tylko M1.
              SizedBox(
                width: 52,
                child: doorSide == DoorSide.left ? _doorSideIndicator(DoorSide.left) : null,
              ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _clockLabel,
                      style: const TextStyle(
                        fontSize: 48,
                        fontWeight: FontWeight.bold,
                        fontFamily: 'monospace',
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_selectedStop != null) ...[
                      Text(
                        'Odjazd wg rozkładu: ${_selectedStop!.scheduledLabel}',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: color,
                        ),
                      ),
                      if (_followingDeltaSeconds != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Wg następstwa: ${_labelForDelta(_followingDeltaSeconds)}',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: _colorForDelta(_followingDeltaSeconds),
                          ),
                        ),
                      ],
                      if (doorSideChanged) ...[
                        const SizedBox(height: 6),
                        _doorSideChangeBar(previousDoorSide, doorSide),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.check_circle, color: color, size: 20),
                          const SizedBox(width: 8),
                          Text(
                            _confirmations[_selectedStop!.sequence] != null
                                ? 'Dotknij, by potwierdzić ponownie odjazd'
                                : 'Dotknij, by potwierdzić odjazd',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: color,
                            ),
                          ),
                        ],
                      ),
                      if (_confirmations[_selectedStop!.sequence] != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Odjazd potwierdzony o '
                          '${_formatSeconds(_confirmations[_selectedStop!.sequence]!.actualSeconds)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.grey,
                          ),
                        ),
                      ],
                    ] else
                      const Text('Wybierz aktualny przystanek z listy powyżej'),
                  ],
                ),
              ),
              SizedBox(
                width: 52,
                child: doorSide == DoorSide.right ? _doorSideIndicator(DoorSide.right) : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _obiegLabel(String obiegNumber, bool hasNight) {
    final typeLabel = obiegNumber.obiegType.label;
    final suffix = typeLabel.isEmpty ? '' : ' ($typeLabel)';
    return '$obiegNumber$suffix${hasNight ? ' 🌙' : ''}';
  }

  Color _colorForDelta(int? delta) {
    if (delta == null) return Colors.grey;
    final absDelta = delta.abs();
    if (absDelta <= 30) return Colors.green;
    if (delta < 0) return Colors.lightBlue;
    if (absDelta <= 300) return Colors.orange;
    return Colors.red;
  }

  String _labelForDelta(int? delta) {
    if (delta == null) return '';
    if (delta.abs() <= 30) return 'PUNKTUALNIE';
    final mins = delta.abs() ~/ 60;
    final secs = delta.abs() % 60;
    final timeLabel = '${mins}m ${secs.toString().padLeft(2, '0')}s';
    return delta > 0 ? 'OPÓŹNIENIE $timeLabel' : 'WYPRZEDZENIE $timeLabel';
  }

  /// Krótka etykieta do odznak na liście, np. "+1m20s" / "-0m45s" / "PUNKTUALNIE".
  String _shortDeltaLabel(int delta) {
    if (delta.abs() <= 30) return 'PUNKTUALNIE';
    final mins = delta.abs() ~/ 60;
    final secs = delta.abs() % 60;
    final sign = delta > 0 ? '+' : '-';
    return '$sign${mins}m${secs.toString().padLeft(2, '0')}s';
  }

  String _formatSeconds(int seconds) {
    String two(int v) => v.toString().padLeft(2, '0');
    final h = (seconds ~/ 3600) % 24;
    final m = (seconds ~/ 60) % 60;
    final s = seconds % 60;
    return '${two(h)}:${two(m)}:${two(s)}';
  }
}

/// Kilka strzałek (">" albo "<") przesuwających się w poprzek paska w
/// [_PunctualityClockScreenState._doorSideChangeBar], każda z przesuniętą
/// fazą względem [progress] — daje wrażenie ciągłego "płynięcia" w stronę
/// [pointRight] ? prawa : lewa, zamiast pojedynczej strzałki skaczącej od
/// razu z powrotem na start.
class _FlowingArrowsPainter extends CustomPainter {
  final double progress;
  final bool pointRight;
  final Color color;

  _FlowingArrowsPainter({
    required this.progress,
    required this.pointRight,
    required this.color,
  });

  static const _arrowCount = 3;
  static const _arrowHalfSize = 5.0;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    for (var i = 0; i < _arrowCount; i++) {
      final phase = (progress + i / _arrowCount) % 1.0;
      // Narasta i zanika w środku przebiegu zamiast pojawiać/znikać nagle
      // na krawędziach paska.
      final opacity = sin(phase * pi).clamp(0.0, 1.0);
      if (opacity <= 0.02) continue;
      final x = pointRight ? phase * size.width : (1 - phase) * size.width;
      final y = size.height / 2;
      final path = Path();
      if (pointRight) {
        path.moveTo(x - _arrowHalfSize, y - _arrowHalfSize);
        path.lineTo(x, y);
        path.lineTo(x - _arrowHalfSize, y + _arrowHalfSize);
      } else {
        path.moveTo(x + _arrowHalfSize, y - _arrowHalfSize);
        path.lineTo(x, y);
        path.lineTo(x + _arrowHalfSize, y + _arrowHalfSize);
      }
      canvas.drawPath(path, paint..color = color.withValues(alpha: opacity));
    }
  }

  @override
  bool shouldRepaint(covariant _FlowingArrowsPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.pointRight != pointRight ||
      oldDelegate.color != color;
}
