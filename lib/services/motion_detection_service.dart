import 'dart:async';
import 'dart:math';

import 'package:sensors_plus/sensors_plus.dart';

import 'linear_acceleration_stream.dart';
import 'motion_settings_service.dart';

typedef MotionStreamFactory = Stream<UserAccelerometerEvent> Function(
  Duration samplingPeriod, {
  void Function()? onFallback,
});

/// Eksperymentalne wykrywanie odjazdu na podstawie akcelerometru telefonu
/// (bez GPS — pod ziemią i tak nie działa). `userAccelerometerEventStream`
/// to już przyspieszenie LINIOWE (grawitacja odjęta przez system, wartości w
/// realnych m/s² — na Androidzie odpowiednik czujnika TYPE_LINEAR_ACCELERATION),
/// więc nie trzeba zmieniać samego czujnika. Prosta heurystyka progowa:
/// kilka kolejnych próbek z rzędu powyżej progu czułości = uznajemy, że
/// skład ruszył. Wymaga telefonu nieruchomo zamocowanego w kabinie i
/// realnych testów w terenie przed udostępnieniem szerszemu gronu
/// maszynistów.
class MotionDetectionService {
  /// Seam wyłącznie do testów jednostkowych — produkcyjnie zawsze
  /// [linearAccelerationStream] (właściwy czujnik, a w razie jego braku
  /// surowy akcelerometr z odfiltrowaną grawitacją — patrz tam).
  MotionDetectionService({MotionStreamFactory? streamFactory})
      : _streamFactory = streamFactory ?? _sensorStream;

  static Stream<UserAccelerometerEvent> _sensorStream(
    Duration samplingPeriod, {
    void Function()? onFallback,
  }) =>
      linearAccelerationStream(samplingPeriod: samplingPeriod, onFallback: onFallback);

  final MotionStreamFactory _streamFactory;

  StreamSubscription<UserAccelerometerEvent>? _sub;
  Timer? _watchdog;
  int _samplesSinceStart = 0;
  DateTime? _aboveThresholdSince;
  DateTime? _lastTrigger;
  DateTime? _quietSince;
  DateTime? _notQuietSince;
  DateTime? _startedAt;
  bool _armedForStreak = false;
  Duration _cooldown = defaultCooldown;
  Duration _minArmDelay = Duration.zero;
  bool _armOnlyOnFreshQuiet = false;

  // Krótki bufor szczytu — ta sama technika/okno co
  // MotionCalibrationService._buffer — do ciągłej nauki progów per model
  // taboru (patrz AdaptiveMotionProfileService), NIEZALEŻNIE od aktualnego
  // sensitivity, żeby prawdziwy szczyt ruszenia był poprawny nawet zanim
  // dany model zostanie nauczony.
  final List<({DateTime time, double value})> _peakBuffer = [];
  static const _peakBufferWindow = Duration(milliseconds: 2500);

  // Szczyt wartości bezwzględnej w TRWAJĄCEJ ciszy — w chwili uzbrojenia
  // zamrażamy go jako [lastQuietFloorPeak], czyli "jak głośny był ten
  // konkretny postój" (drgania/bujanie w tunelu też się tu liczą, jeśli
  // mieszczą się w paśmie ciszy).
  double? _currentQuietRunPeak;
  double? _lastQuietFloorPeak;

  /// Jak długo odczyty muszą NIEPRZERWANIE utrzymywać się powyżej progu
  /// czułości, zanim w ogóle liczy się to jako potencjalny odjazd — patrz
  /// [defaultMinSustainedMotion]. Zastąpiło wcześniejsze liczenie "4 kolejne
  /// próbki" (przy 20ms próbkowania to raptem ~80ms) — realny, mierzony w
  /// czasie próg jest niezależny od faktycznej częstotliwości dostarczania
  /// próbek (może się wahać/dławić) i ma sensowną, dającą się dostroić
  /// jednostkę.
  static const Duration defaultMinSustainedMotion = Duration(
    milliseconds: 400,
  );

  /// Domyślny odstęp minimalny między kolejnymi wykryciami, gdy administrator
  /// nie skonfigurował jeszcze czasu przejazdu dla danego szlaku (patrz
  /// SzlakTravelTimeService) — dotychczasowa stała wartość.
  static const Duration defaultCooldown = Duration(seconds: 20);

  /// Ile czasu odczyty muszą nieprzerwanie utrzymywać się w paśmie
  /// [defaultQuietTolerance] wokół zera, zanim kolejny ciąg próbek powyżej
  /// progu w ogóle może się liczyć do wykrycia — odrzuca szarpnięcie przy
  /// twardym hamowaniu tuż przed zatrzymaniem (skład jeszcze się nie
  /// zatrzymał, więc nie było prawdziwego bezruchu), nie odrzucając
  /// prawdziwego ruszenia (zawsze poprzedzonego realnym postojem na stacji,
  /// znacznie dłuższym niż ten okres).
  static const Duration defaultQuietPeriod = Duration(
    milliseconds: 2500,
  );

  /// Pasmo wokół zera, w którym próbka liczy się jako bezruch (patrz
  /// [defaultQuietPeriod]) — MUSI być pasmem wartości bezwzględnej, nie samym
  /// porównaniem "< sensitivity": czujnik nigdy nie pokaże dokładnie 0, a
  /// twarde hamowanie daje dużą wartość ZE ZNAKIEM PRZECIWNYM do ruszania,
  /// która była błędnie liczona jako bezruch przy porównaniu bez wartości
  /// bezwzględnej.
  static const double defaultQuietTolerance = 0.10;

  /// Po tylu sekundach od [start] bez minimum [watchdogMinSamples] próbek
  /// uznajemy, że strumień czujnika jest martwy, i zwijamy nasłuch
  /// ([onUnavailable]). Prawdziwy akcelerometr przy gameInterval (20 ms)
  /// daje w tym czasie setki próbek, więc próg jest z ogromnym zapasem.
  /// Potrzebne, bo na web (sensors_plus 7.1.0) strumień userAccelerometer
  /// NIGDY nie zgłasza błędu: w Safari (brak LinearAccelerationSensor)
  /// dostarcza dokładnie jedną zerową próbkę, a w Chrome odczyty trafiają
  /// przez błąd biblioteki do kontrolera żyroskopu — w obu przypadkach
  /// `onError` nie odpali, `_sub` zostaje ustawiony, a UI pokazuje zieloną
  /// ikonę "czujnik aktywny" przy nasłuchu, który nigdy nic nie wykryje.
  ///
  /// TYLKO NA WEB (wywołujący przekazuje `watchdogTimeout` wyłącznie tam,
  /// domyślnie watchdoga nie ma): Android 9+ i iOS nie dostarczają zdarzeń
  /// akcelerometru aplikacji w tle, a zegar punktualności potrafi
  /// uruchomić nasłuch z timera, gdy telefon leży zablokowany w kieszeni
  /// (koniec przerwy, zmiana zamknięć) — watchdog uznałby wtedy żywy czujnik
  /// za martwy, wyłączył auto-wykrywanie i pokazał mylący komunikat.
  static const Duration defaultWatchdogTimeout = Duration(seconds: 5);
  static const int watchdogMinSamples = 3;

  bool get isActive => _sub != null;

  /// Szczyt (wartość bezwzględna) ze ostatnich ~2,5s — kandydat na próbkę
  /// "szczytu ruszenia" do AdaptiveMotionProfileService, brany w chwili
  /// ręcznego potwierdzenia odjazdu przez ekran wywołujący.
  double? get recentPeak {
    if (_peakBuffer.isEmpty) return null;
    return _peakBuffer
        .reduce((a, b) => a.value.abs() >= b.value.abs() ? a : b)
        .value;
  }

  /// Szczyt szumu z ostatniego ZAKOŃCZONEGO (uzbrojonego) okresu ciszy —
  /// kandydat na próbkę "poziomu szumu postoju" do AdaptiveMotionProfileService.
  double? get lastQuietFloorPeak => _lastQuietFloorPeak;

  /// Wartość próbki brana pod uwagę przy progowaniu. [MotionAxis.magnitude]
  /// (`sqrt(x²+y²+z²)`) jest z definicji bez znaku — wektor nie ma
  /// kierunku — więc NIE odróżnia ruszenia od hamowania; to ograniczenie
  /// matematyczne, zostaje jako tryb "legacy" dla urządzeń, które go już
  /// używają. Dla pojedynczej osi zwracamy wartość ZE ZNAKIEM (bez `abs()`)
  /// — dopiero to pozwala progować tylko na przyspieszanie w jedną stronę,
  /// ignorując hamowanie (przeciwny znak). To, czy "do przodu" wychodzi na
  /// plus czy minus, zależy od sposobu zamontowania telefonu w kabinie i
  /// nie da się tego z góry założyć — stąd [axisInverted] w [start].
  double _sampleValue(UserAccelerometerEvent event, MotionAxis axis) {
    switch (axis) {
      case MotionAxis.magnitude:
        return sqrt(event.x * event.x + event.y * event.y + event.z * event.z);
      case MotionAxis.x:
        return event.x;
      case MotionAxis.y:
        return event.y;
      case MotionAxis.z:
        return event.z;
    }
  }

  void start({
    required double sensitivity,
    required void Function() onDepartureDetected,
    MotionAxis axis = MotionAxis.magnitude,
    bool axisInverted = false,
    Duration cooldown = defaultCooldown,
    Duration quietPeriod = defaultQuietPeriod,
    double quietTolerance = defaultQuietTolerance,
    Duration minArmDelay = Duration.zero,
    Duration minSustainedMotion = defaultMinSustainedMotion,
    bool armOnlyOnFreshQuiet = false,
    void Function()? onUnavailable,
    Duration? watchdogTimeout,
    void Function()? onFallbackToRawAccelerometer,
  }) {
    // OSTATNIE wywołanie wygrywa, nie pierwsze. Wywołujący
    // (PunctualityClockScreen._applyAutoDetectMethod) jest fire-and-forget i
    // między swoim stop() a start() ma kilka await-ów (Firestore, SQLite) —
    // dwa nakładające się wywołania (szybka zmiana przystanku) kończyły się
    // tak, że pierwsze, które dobiegło do start(), uruchamiało nasłuch z
    // cooldown/minArmDelay POPRZEDNIEGO odcinka, a aktualne trafiało na
    // `_sub != null` i było po cichu ignorowane — detektor uzbrajał się w
    // złej strefie dla bieżącego przystanku.
    stop();
    _aboveThresholdSince = null;
    // Bez tego resetu cooldown nowego odcinka liczył się od WYZWOLENIA
    // POPRZEDNIEGO odcinka (ten sam obiekt serwisu żyje przez cały kurs;
    // _confirmDeparture zawsze robi stop() tuż przed start() dla kolejnego
    // przystanku) — a nie od startu bieżącego nasłuchu. Dla metody "profil
    // wzorcowy", gdzie cooldown to CAŁY czas przejazdu odcinka, to
    // praktycznie blokowało wykrycie na większości/całym nowym odcinku,
    // dopóki nie minął cooldown liczony od poprzedniego (już nieaktualnego)
    // zdarzenia — stąd "czasem nie zalicza odjazdu".
    _lastTrigger = null;
    _quietSince = null;
    _notQuietSince = null;
    _armedForStreak = false;
    _cooldown = cooldown;
    _minArmDelay = minArmDelay;
    _armOnlyOnFreshQuiet = armOnlyOnFreshQuiet;
    _startedAt = DateTime.now();
    _peakBuffer.clear();
    _currentQuietRunPeak = null;
    _lastQuietFloorPeak = null;
    _samplesSinceStart = 0;
    if (watchdogTimeout != null) {
      _watchdog = Timer(watchdogTimeout, () {
        if (_sub == null || _samplesSinceStart >= watchdogMinSamples) return;
        stop();
        onUnavailable?.call();
      });
    }
    _sub = _streamFactory(SensorInterval.gameInterval, onFallback: onFallbackToRawAccelerometer).listen(
      (event) {
        _samplesSinceStart++;
        var value = _sampleValue(event, axis);
        if (axisInverted && axis != MotionAxis.magnitude) value = -value;

        final now = DateTime.now();
        _peakBuffer.add((time: now, value: value));
        _peakBuffer.removeWhere(
          (s) => now.difference(s.time) > _peakBufferWindow,
        );
        // Bezruch = wartość bezwzględna w wąskim paśmie wokół zera, NIE
        // "< sensitivity" — sensitivity to (dużo szerszy) próg wykrycia
        // odjazdu w jedną stronę, a twarde hamowanie/szarpnięcie daje dużą
        // wartość ZE ZNAKIEM PRZECIWNYM, która przy porównaniu bez wartości
        // bezwzględnej też wypadała poniżej sensitivity — błędnie licząc
        // moment hamowania jako postój i uzbrajając wykrywanie, zanim skład
        // faktycznie się zatrzymał.
        if (value.abs() <= quietTolerance) {
          // Cisza — licz czas nieprzerwanego bezruchu; po przekroczeniu
          // [quietPeriod] uzbrój wykrywanie i trzymaj je uzbrojone przez całą
          // kolejną jazdę. CELOWO nie rozbrajamy tu ponownie przy każdej
          // cichej próbce — dopóki [_armedForStreak] nie zostanie zużyte
          // przez faktyczne wykrycie, zostaje uzbrojone. Inaczej pojedynczy,
          // chwilowy spadek poniżej progu w trakcie prawdziwego ruszenia
          // (zwykły szum czujnika, nie do uniknięcia w realnych danych)
          // rozbrajałby wykrywanie aż do następnego przystanku, bo drugiej
          // takiej samej długiej ciszy już nie będzie, dopóki skład jedzie.
          //
          // [_minArmDelay] dodatkowo blokuje uzbrojenie, dopóki od startu
          // nasłuchu (patrz [start]) nie minie skonfigurowana część
          // oczekiwanego czasu przejazdu szlaku — zbyt wczesny postój (np.
          // nieplanowany postój sygnałowy w tunelu, tuż po odjeździe) fizycznie
          // nie może być jeszcze dotarciem do kolejnej stacji.
          //
          // Domyślnie ten warunek liczy się względem TERAZ, nie względem
          // początku BIEŻĄCEJ ciszy — celowo: przy terminalowym postoju na
          // pętli skład STOI już od dawna, więc uzbrojenie ma się włączyć w
          // chwili upłynięcia opóźnienia, niezależnie kiedy zaczęła się cisza.
          // [_armOnlyOnFreshQuiet] odwraca to dla 3. metody auto-wykrywania
          // (profil wzorcowy, patrz PunctualityClockScreen._resolveCooldown):
          // tam [_minArmDelay] to policzony z realnego przejazdu początek
          // strefy hamowania, więc nieplanowany postój w tunelu, który
          // ZACZĄŁ się PRZED tą granicą i trwa jeszcze po jej przekroczeniu,
          // NIE powinien uzbrajać wykrywania — dopiero cisza, która zaczyna
          // się JUŻ PO granicy, może być prawdziwym przyjazdem.
          _currentQuietRunPeak = _currentQuietRunPeak == null
              ? value.abs()
              : max(_currentQuietRunPeak!, value.abs());
          _quietSince ??= now;
          final delayElapsed = _armOnlyOnFreshQuiet
              ? _quietSince!.difference(_startedAt!) >= _minArmDelay
              : now.difference(_startedAt!) >= _minArmDelay;
          if (!_armedForStreak && now.difference(_quietSince!) >= quietPeriod && delayElapsed) {
            _armedForStreak = true;
            _lastQuietFloorPeak = _currentQuietRunPeak;
          }
          _aboveThresholdSince = null;
          _notQuietSince = null;
          return;
        }
        // Nie-cisza — ale to może być tylko chwilowe szarpnięcie (np.
        // zamknięcie drzwi w Alstomach), a nie prawdziwe przerwanie postoju.
        // Tak samo jak [minSustainedMotion] chroni próg wykrycia odjazdu
        // przed pojedynczym mechanicznym wstrząsem, tak samo musi chronić
        // [_quietSince]/[_currentQuietRunPeak] — inaczej krótkie szarpnięcie
        // tuż przed prawdziwym odjazdem zerowało odliczany czas ciszy i
        // [_armedForStreak] nigdy nie zdążyło się uzbroić, zanim zaczął się
        // faktyczny, trwały ruch — realny odjazd przechodził niewykryty.
        // Dopiero NIEPRZERWANE utrzymywanie się poza pasmem ciszy przez
        // [minSustainedMotion] liczy się jako prawdziwe przerwanie postoju.
        _notQuietSince ??= now;
        if (now.difference(_notQuietSince!) >= minSustainedMotion) {
          _quietSince = null;
          _currentQuietRunPeak = null;
        }

        if (!_armedForStreak) return;
        if (value < sensitivity) {
          // Poniżej progu (ale nie cisza — np. szarpnięcie w przeciwną
          // stronę albo powrót do zera po krótkim impulsie) — przerywa
          // NIEPRZERWANY ciąg, dokładnie jak dawniejsze czyszczenie okna
          // próbek. Chwilowy mechaniczny wstrząs (np. zamknięcie drzwi w
          // Alstomach) zwykle wraca poniżej progu w ułamku sekundy, więc
          // nigdy nie utrzyma się nieprzerwanie przez [minSustainedMotion].
          _aboveThresholdSince = null;
          return;
        }
        _aboveThresholdSince ??= now;
        if (now.difference(_aboveThresholdSince!) < minSustainedMotion) return;

        if (_lastTrigger != null && now.difference(_lastTrigger!) < _cooldown) {
          _aboveThresholdSince = null;
          return;
        }
        _lastTrigger = now;
        _aboveThresholdSince = null;
        _armedForStreak = false;
        onDepartureDetected();
      },
      onError: (_) {
        // Tu trafia już tylko błąd SUROWEGO akcelerometru (właściwy czujnik
        // ma zapas w linearAccelerationStream) — czujników naprawdę nie ma
        // (desktop) i nie ma czego nasłuchiwać. Zieloną ikonę gasi
        // onUnavailable, żeby UI nie kłamało.
        stop();
        onUnavailable?.call();
      },
      cancelOnError: true,
    );
  }

  void stop() {
    _watchdog?.cancel();
    _watchdog = null;
    _sub?.cancel();
    _sub = null;
    _aboveThresholdSince = null;
    _quietSince = null;
    _notQuietSince = null;
    _armedForStreak = false;
    _peakBuffer.clear();
    _currentQuietRunPeak = null;
    _lastQuietFloorPeak = null;
  }

  void dispose() => stop();
}
