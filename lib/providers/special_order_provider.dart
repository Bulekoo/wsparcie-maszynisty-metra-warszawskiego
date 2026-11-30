import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/capability.dart';
import '../models/special_order.dart';
import '../services/auth_service.dart' show AppUser;
import '../services/special_order_sync_service.dart';

/// Po ilu godzinach od wydania niepotwierdzony rozkaz jest „zaległy".
/// Rozkaz dotyczy jednego pociągu i jednej jazdy: taki, który przeleżał
/// niepotwierdzony pół doby, najpewniej dotyczy dawno zakończonej służby.
/// Nie może po uruchomieniu aplikacji stanąć na pełnym ekranie jak świeżo
/// podyktowany — maszynista potwierdziłby odruchowo zezwolenie, którego nikt
/// mu dziś nie dawał. Zostaje widoczny (pasek, góra listy) do zgłoszenia
/// dyspozytorowi.
const kSpecialOrderStaleAfter = Duration(hours: 12);

/// Komunikat po potwierdzeniu, na które serwer nie odpowiedział w limicie
/// czasu. Własny, bo ogólny („sprawdź listę rozkazów, zanim powtórzysz")
/// tutaj by mylił: lista pokazuje wyłącznie stan z serwera, więc dopóki
/// rozkaz na niej czeka — NIE jest potwierdzony, a ponowienie jest
/// bezpieczne (serwis nie potwierdza drugi raz).
const kSpecialOrderAckNoResponse = 'Brak odpowiedzi serwera — rozkaz NIE jest jeszcze potwierdzony. '
    'Spróbuj ponownie; ponowienie nie potwierdzi go dwa razy.';

/// Komunikat po nieudanym potwierdzeniu — czysta funkcja, do testów.
String describeAcknowledgeError(Object error) {
  final noResponse =
      error is TimeoutException || (error is FirebaseException && error.code == 'deadline-exceeded');
  return noResponse ? kSpecialOrderAckNoResponse : describeSpecialOrderError(error);
}

/// Co się stało z rozkazem — zdarzenie do JEDNORAZOWEJ reakcji interfejsu
/// (wibracja, powiadomienie). Sam stan (co czeka, co odwołano) jest
/// w [SpecialOrderProvider.pending] i [SpecialOrderProvider.revocationNotices].
enum SpecialOrderEventKind {
  /// Rozkaz czeka na potwierdzenie i ta sesja widzi go pierwszy raz — także
  /// rozkaz zastany przy starcie aplikacji (o ile nie jest zaległy).
  received,

  /// Wydający odwołał rozkaz (czekający albo już potwierdzony).
  revoked,

  /// Odłożony rozkaz dalej czeka na potwierdzenie. Tego zdarzenia provider
  /// sam nie wysyła — tworzy je bramka (IncomingSpecialOrderGate), bo tylko
  /// ona wie, co maszynista odłożył.
  reminder,
}

class SpecialOrderEvent {
  final SpecialOrderEventKind kind;
  final SpecialOrder order;

  const SpecialOrderEvent(this.kind, this.order);

  @override
  String toString() => 'SpecialOrderEvent(${kind.name}, ${order.id})';
}

/// Pamięć „Rozumiem" przy odwołaniach — które informacje o odwołaniu
/// maszynista już zamknął. Trwała (poza sesją), bo bez niej są tylko dwa złe
/// wyjścia: po ponownym uruchomieniu aplikacji albo NIE pokazać odwołania,
/// które przyszło, gdy była zamknięta (maszynista dalej uważa zezwolenie za
/// ważne), albo pokazywać w kółko te same, dawno przeczytane.
abstract class SpecialOrderNoticeStore {
  Future<Set<String>> loadDismissedRevocations(String uid);

  Future<void> saveDismissedRevocations(String uid, Set<String> orderIds);
}

/// Pamięć na czas życia obiektu — do testów.
class MemorySpecialOrderNoticeStore implements SpecialOrderNoticeStore {
  final Map<String, Set<String>> _byUid = {};

  @override
  Future<Set<String>> loadDismissedRevocations(String uid) async => {...?_byUid[uid]};

  @override
  Future<void> saveDismissedRevocations(String uid, Set<String> orderIds) async {
    _byUid[uid] = {...orderIds};
  }
}

/// Pamięć w SharedPreferences, osobno dla każdego konta na urządzeniu.
class PrefsSpecialOrderNoticeStore implements SpecialOrderNoticeStore {
  static String _key(String uid) => 'special_orders_dismissed_revocations_$uid';

  @override
  Future<Set<String>> loadDismissedRevocations(String uid) async {
    final prefs = await SharedPreferences.getInstance();
    return {...?prefs.getStringList(_key(uid))};
  }

  @override
  Future<void> saveDismissedRevocations(String uid, Set<String> orderIds) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key(uid), orderIds.toList());
  }
}

/// Rozkazy szczególne adresowane do zalogowanej osoby — na żywo.
///
/// Jedno źródło prawdy dla bramki nad całą aplikacją
/// (IncomingSpecialOrderGate), listy „Rozkazy szczególne" i ekranu jednego
/// rozkazu: wszystkie trzy muszą zgadzać się co do tego, czy rozkaz jest
/// potwierdzony.
///
/// Zasada, od której nie ma wyjątków: stan rozkazu to stan PRZYJĘTY PRZEZ
/// SERWER. Serwis zapisuje transakcjami, więc strumień nigdy nie pokazuje
/// własnego, niewysłanego zapisu tego urządzenia — gdy mówi „potwierdzony",
/// rozkaz jest potwierdzony (także gdy lokalna próba skończyła się limitem
/// czasu), a gdy mówi „czeka" — czeka. Provider niczego w tym obrazie nie
/// maskuje; jedyne, co dokłada, to stan potwierdzony już odpowiedzią serwera
/// na własny zapis, zanim doniesie go strumień (patrz [_ahead]).
class SpecialOrderProvider extends ChangeNotifier {
  SpecialOrderProvider({
    SpecialOrderSyncService? service,
    DateTime Function()? now,
    SpecialOrderNoticeStore? noticeStore,
    this.streamRetryDelay = const Duration(seconds: 10),
    this.offlineWarningDelay = const Duration(seconds: 20),
  })  : _service = service ?? SpecialOrderSyncService(),
        _now = now ?? DateTime.now,
        _noticeStore = noticeStore ?? PrefsSpecialOrderNoticeStore();

  /// Odwołanie zastane przy starcie (bez zaobserwowanej zmiany stanu)
  /// pokazujemy tylko, gdy jest świeże: starsze dotyczy rozkazu z dawno
  /// zakończonej służby, a nowe urządzenie nie ma pamięci „Rozumiem" i
  /// zasypałoby maszynistę całą historią.
  static const recentRevocationWindow = Duration(hours: 12);

  /// Ile zamkniętych informacji o odwołaniu pamiętamy na urządzeniu.
  static const _dismissedLimit = 200;

  final SpecialOrderSyncService _service;
  final DateTime Function() _now;
  final SpecialOrderNoticeStore _noticeStore;

  /// Po ilu sekundach ponawiamy zerwany nasłuch (potem dwa razy dłużej, do
  /// minuty). Zerwany nasłuch oznacza, że maszynista NIE zobaczy rozkazu, o
  /// którym dyspozytor myśli, że doszedł — nie może czekać na dotknięcie.
  final Duration streamRetryDelay;

  /// Jak długo lista musi nieprzerwanie pochodzić z pamięci urządzenia,
  /// zanim powiemy „brak połączenia". Pierwsza migawka po starcie bywa z
  /// pamięci przez chwilę także przy dobrej sieci — ostrzeżenie migające
  /// przy każdym uruchomieniu nauczyłoby maszynistów je ignorować.
  final Duration offlineWarningDelay;

  String? _uid;
  String _displayName = '';
  bool _expectsOrders = false;

  /// Rośnie przy każdej zmianie konta — odpowiedzi asynchroniczne z
  /// poprzedniego konta (nasłuch, zapis w toku) są po niej ignorowane.
  int _generation = 0;
  bool _disposed = false;

  StreamSubscription<SpecialOrdersSnapshot>? _sub;
  Timer? _retryTimer;
  int _failedAttempts = 0;

  List<SpecialOrder> _raw = const [];
  List<SpecialOrder> _orders = const [];
  bool _loading = false;
  String? _streamError;

  /// Serwer nie potwierdził aktualności listy (migawka z pamięci urządzenia
  /// albo jeszcze żadnej).
  bool _fromCache = false;
  bool _offline = false;
  Timer? _offlineTimer;

  /// Stan z ostatniego przeliczenia — do wykrycia PRZEJŚCIA w „odwołany".
  final Map<String, SpecialOrderStatus> _seenStatus = {};

  /// Rozkazy, dla których zdarzenie „nowy rozkaz" już poszło.
  final Set<String> _announced = {};
  final List<SpecialOrderEvent> _events = [];

  final List<String> _revocationNoticeIds = [];
  Set<String> _dismissedRevocations = {};

  final Set<String> _ackInFlight = {};
  final Map<String, String> _ackErrors = {};

  /// Stan rozkazu znany z ODPOWIEDZI SERWERA na własne potwierdzenie
  /// (przyjęte albo odrzucone, bo rozkaz jest już odwołany), którego
  /// strumień jeszcze nie doniósł. Bez tego maszynista po „zapisano" przez
  /// chwilę dalej widziałby „czeka", a po odwołaniu — przycisk potwierdzenia,
  /// który nic nie robi. Wpis znika, gdy tylko strumień pokaże rozkaz w
  /// stanie innym niż „czeka".
  final Map<String, SpecialOrder> _ahead = {};

  bool get isBound => _uid != null;

  String? get boundUid => _uid;

  /// Czy to konto spodziewa się rozkazów (prowadzi pociągi). Decyduje
  /// wyłącznie o tym, czy pokazywać ostrzeżenia o braku łączności z listą
  /// rozkazów — dyspozytor czy administrator nie ma co oglądać paska „nowe
  /// rozkazy mogą nie docierać". Sam rozkaz pokazujemy każdemu adresatowi.
  bool get expectsOrders => _expectsOrders;

  /// True od podpięcia konta do pierwszej migawki (albo błędu).
  bool get loading => _loading;

  /// Komunikat, gdy nasłuch rozkazów jest zerwany; null, gdy działa.
  String? get streamError => _streamError;

  /// Lista NIE jest potwierdzona przez serwer: pochodzi z pamięci urządzenia
  /// albo pierwsze pobranie jeszcze trwa. Pusta lista w tym stanie nie
  /// znaczy „brak rozkazów". Bywa prawdą przez chwilę przy każdym starcie —
  /// do ostrzegania służy [offline].
  bool get fromCache => _uid != null && _fromCache;

  /// Brak połączenia z serwerem rozkazów: stan [fromCache] trwa nieprzerwanie
  /// co najmniej [offlineWarningDelay]. Nowe rozkazy i odwołania mogą nie
  /// docierać, a lista może być nieaktualna.
  bool get offline => _offline;

  /// Wszystkie rozkazy adresowane do tej osoby, najnowsze pierwsze.
  List<SpecialOrder> get orders => _orders;

  /// Rozkazy czekające na potwierdzenie (także zaległe), w kolejności
  /// WYDANIA (najstarszy pierwszy) — tak, jak były dyktowane i jak trzeba je
  /// czytać.
  List<SpecialOrder> get pending =>
      [for (final o in _orders.reversed) if (o.awaitsAcknowledgement) o];

  /// Czy rozkaz jest zaległy: czeka na potwierdzenie dłużej niż
  /// [kSpecialOrderStaleAfter] od wydania.
  bool isStale(SpecialOrder order) => _isStaleAt(order, _now());

  static bool _isStaleAt(SpecialOrder order, DateTime now) =>
      order.awaitsAcknowledgement && now.difference(order.issuedAt) > kSpecialOrderStaleAfter;

  /// Czekające rozkazy, które NIE są zaległe — te stają na pełnym ekranie.
  List<SpecialOrder> get freshPending {
    final now = _now();
    return [for (final o in pending) if (!_isStaleAt(o, now)) o];
  }

  /// Zaległe niepotwierdzone rozkazy — do zgłoszenia dyspozytorowi.
  List<SpecialOrder> get stalePending {
    final now = _now();
    return [for (final o in pending) if (_isStaleAt(o, now)) o];
  }

  /// Odwołane rozkazy, o których maszynista jeszcze nie powiedział
  /// „Rozumiem" — w kolejności, w jakiej odwołania zauważono.
  List<SpecialOrder> get revocationNotices => [
        for (final id in _revocationNoticeIds) ?byId(id),
      ];

  SpecialOrder? byId(String id) {
    for (final o in _orders) {
      if (o.id == id) return o;
    }
    return null;
  }

  bool isAcknowledging(String orderId) => _ackInFlight.contains(orderId);

  /// Komunikat po nieudanym potwierdzeniu tego rozkazu (do ponowienia).
  /// Znika sam, gdy rozkaz przestaje czekać — także wtedy, gdy zapis uznany
  /// za nieudany (limit czasu) jednak doszedł i strumień to pokazał.
  String? acknowledgeErrorFor(String orderId) => _ackErrors[orderId];

  /// Oddaje zdarzenia, na które interfejs jeszcze nie zareagował, i czyści
  /// kolejkę — każde zdarzenie wychodzi stąd dokładnie raz. Kolejka (a nie
  /// strumień rozgłoszeniowy), żeby zdarzenie nie przepadło, gdy bramka
  /// zamontuje się chwilę po pierwszej migawce.
  List<SpecialOrderEvent> takeEvents() {
    final taken = List<SpecialOrderEvent>.of(_events);
    _events.clear();
    return taken;
  }

  /// Podpina konto z AuthProvider: zatwierdzone konto słucha swoich
  /// rozkazów, brak konta (wylogowanie) czyści stan. Nasłuch NIE zależy od
  /// uprawnienia jazdy — rozkaz jest adresowany do konkretnej osoby i jeśli
  /// wydający ją wskazał, ma go zobaczyć; nasłuch u kogoś, kto rozkazów nie
  /// dostaje, to jedno puste zapytanie. Uprawnienie jazdy zapamiętujemy
  /// tylko po to, żeby wiedzieć, komu pokazywać ostrzeżenia o łączności
  /// ([expectsOrders]).
  void bindUser(AppUser? user) {
    if (user == null || !user.exists || !user.approved) {
      unbind();
    } else {
      bind(user.uid, user.displayName, expectsOrders: user.can(Capability.drive));
    }
  }

  /// Zaczyna słuchać rozkazów konta [uid]. Ponowne wywołanie dla tego
  /// samego konta tylko odświeża nazwisko i [expectsOrders] — wolno wołać
  /// przy każdej zmianie AuthProvider, także w trakcie budowania drzewa
  /// (powiadomienie słuchaczy idzie mikrozadaniem, nie synchronicznie).
  void bind(String uid, String displayName, {bool expectsOrders = true}) {
    _displayName = displayName;
    if (uid == _uid) {
      if (expectsOrders != _expectsOrders) {
        _expectsOrders = expectsOrders;
        _notifySoon();
      }
      return;
    }
    _reset();
    _uid = uid;
    _expectsOrders = expectsOrders;
    _loading = true;
    final generation = _generation;
    _notifySoon();
    unawaited(_loadNoticesThenListen(uid, generation));
  }

  void unbind() {
    if (_uid == null) return;
    _reset();
    _notifySoon();
  }

  /// Ponawia zerwany nasłuch od razu (przycisk „Spróbuj ponownie").
  void retry() {
    if (_uid == null) return;
    _retryTimer?.cancel();
    _retryTimer = null;
    if (_orders.isEmpty) _loading = true;
    _listen(_generation);
    notifyListeners();
  }

  /// Potwierdza treść i odbiór rozkazu: nazwisko z konta, godzina z zegara.
  /// Zwraca true dopiero, gdy serwer przyjął zapis; do tego czasu rozkaz
  /// zostaje w [pending], a błąd trafia do [acknowledgeErrorFor].
  ///
  /// Rozkaz, który wydający zdążył odwołać, nie daje błędu potwierdzenia:
  /// przechodzi w odwołany i zgłasza się w [revocationNotices] jak każde
  /// odwołanie (wynik: false).
  Future<bool> acknowledge(SpecialOrder order) async {
    final id = order.id;
    if (_uid == null || id.isEmpty || _ackInFlight.contains(id)) return false;
    final generation = _generation;
    final name = _displayName;
    final at = _now();
    _ackInFlight.add(id);
    _ackErrors.remove(id);
    notifyListeners();

    var accepted = false;
    String? error;
    // Stan rozkazu, który potwierdził sam serwer (patrz _ahead).
    SpecialOrder? serverState;
    try {
      await _service.acknowledge(id, receiverName: name, at: at);
      accepted = true;
      serverState = (byId(id) ?? order).acknowledgedCopy(byName: name, at: at);
    } on SpecialOrderRevokedException catch (e) {
      // Serwer odpowiedział: rozkaz jest odwołany. To nie błąd zapisu, tylko
      // odwołanie — pobieramy je (kto, kiedy, dlaczego), żeby pokazać od
      // razu, bez czekania na strumień. Gdyby odczyt się nie udał, zostaje
      // prawdziwy komunikat „został odwołany — nie obowiązuje".
      final actual = await _fetch(id);
      if (actual != null && actual.status == SpecialOrderStatus.revoked) {
        serverState = actual;
      } else {
        error = describeAcknowledgeError(e);
      }
    } catch (e) {
      error = describeAcknowledgeError(e);
      if (e is FirebaseException && e.code == 'permission-denied') {
        // Zabezpieczenie: serwis sam rozpoznaje rozkaz już potwierdzony i
        // odwołany, ale reguły odrzucą zapis także wtedy, gdy stan zmienił
        // się między odczytem a zapisem. Odrzucenie znaczy, że serwer
        // odpowiada, więc pytamy JEGO (nie pamięć urządzenia) o stan
        // faktyczny, zamiast pokazywać mylące „brak uprawnień".
        final actual = await _fetch(id);
        if (actual != null && actual.status != SpecialOrderStatus.issued) {
          error = null;
          serverState = actual;
          accepted = actual.status == SpecialOrderStatus.acknowledged;
        }
      }
    }
    if (generation != _generation || _disposed) return false;
    _ackInFlight.remove(id);
    final streamState = _rawById(id);
    if (serverState != null && streamState != null && streamState.awaitsAcknowledgement) {
      _ahead[id] = serverState;
    }
    _recompute();
    final visible = byId(id);
    if (visible != null && visible.status == SpecialOrderStatus.acknowledged) {
      // Strumień (albo odpowiedź serwera) mówi „potwierdzony" — to jest
      // potwierdzony, cokolwiek stało się z odpowiedzią na tę próbę.
      accepted = true;
    } else if (error != null && (visible == null || visible.awaitsAcknowledgement)) {
      _ackErrors[id] = error;
    }
    _detect();
    notifyListeners();
    return accepted;
  }

  /// „Rozumiem" przy informacji o odwołaniu — więcej się nie pokaże, także
  /// po ponownym uruchomieniu aplikacji.
  void dismissRevocation(String orderId) {
    final uid = _uid;
    if (uid == null) return;
    final removed = _revocationNoticeIds.remove(orderId);
    final added = _dismissedRevocations.add(orderId);
    if (!removed && !added) return;
    if (_dismissedRevocations.length > _dismissedLimit) {
      _dismissedRevocations = _dismissedRevocations.skip(_dismissedRevocations.length - _dismissedLimit).toSet();
    }
    // Zapis pamięci „Rozumiem" jest best-effort: jeśli się nie uda, w
    // najgorszym razie informacja pokaże się jeszcze raz po restarcie.
    unawaited(_noticeStore.saveDismissedRevocations(uid, _dismissedRevocations).catchError((Object e) {
      debugPrint('Nie zapisano zamkniętych informacji o odwołaniu rozkazu: $e');
    }));
    notifyListeners();
  }

  SpecialOrder? _rawById(String id) {
    for (final o in _raw) {
      if (o.id == id) return o;
    }
    return null;
  }

  /// Stan rozkazu prosto z serwera — nigdy z pamięci urządzenia, bo pytamy
  /// właśnie po to, żeby rozstrzygnąć, co serwer przyjął.
  Future<SpecialOrder?> _fetch(String id) async {
    try {
      return await _service.get(id, fromServer: true).timeout(specialOrderWriteTimeout);
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadNoticesThenListen(String uid, int generation) async {
    Set<String> dismissed;
    try {
      // Limit czasu: pamięć „Rozumiem" nie może wstrzymać nasłuchu rozkazów.
      dismissed = await _noticeStore.loadDismissedRevocations(uid).timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Nie wczytano zamkniętych informacji o odwołaniu rozkazu: $e');
      dismissed = {};
    }
    if (generation != _generation || _disposed) return;
    _dismissedRevocations = dismissed;
    _listen(generation);
  }

  void _listen(int generation) {
    final uid = _uid;
    if (uid == null || generation != _generation || _disposed) return;
    unawaited(_sub?.cancel());
    // Dopóki serwer nie potwierdzi listy, liczymy czas „bez połączenia" —
    // także wtedy, gdy żadna migawka nie przyjdzie w ogóle.
    _noteSource(fromCache: true);
    _sub = _service.watchSnapshotsForRecipient(uid).listen(
      (snapshot) {
        if (generation != _generation) return;
        _onSnapshot(snapshot);
      },
      onError: (Object e, StackTrace st) {
        if (generation != _generation) return;
        _onStreamError(e, generation);
      },
    );
  }

  /// Zapamiętuje, skąd jest lista, i pilnuje ostrzeżenia o braku połączenia.
  /// Firestore nie zgłasza utraty sieci błędem strumienia — po prostu
  /// milknie albo oddaje migawkę z pamięci; to jedyny sygnał.
  void _noteSource({required bool fromCache}) {
    _fromCache = fromCache;
    if (!fromCache) {
      _offlineTimer?.cancel();
      _offlineTimer = null;
      _offline = false;
      return;
    }
    if (_offline || _offlineTimer != null) return;
    final generation = _generation;
    _offlineTimer = Timer(offlineWarningDelay, () {
      _offlineTimer = null;
      if (generation != _generation || _disposed) return;
      _offline = true;
      notifyListeners();
    });
  }

  void _onSnapshot(SpecialOrdersSnapshot snapshot) {
    _loading = false;
    _streamError = null;
    _failedAttempts = 0;
    _noteSource(fromCache: snapshot.fromCache);
    _raw = snapshot.orders;
    // Strumień dogonił to, co wiedzieliśmy z odpowiedzi serwera.
    final stillWaiting = {for (final o in _raw) if (o.awaitsAcknowledgement) o.id};
    _ahead.removeWhere((id, _) => !stillWaiting.contains(id));
    _recompute();
    _detect();
    notifyListeners();
  }

  void _onStreamError(Object error, int generation) {
    debugPrint('Nasłuch rozkazów szczególnych zerwany: $error');
    _loading = false;
    _streamError = error is FirebaseException && error.code == 'permission-denied'
        ? 'Brak dostępu do rozkazów szczególnych dla tego konta.'
        : 'Nie udało się połączyć z listą rozkazów szczególnych.';
    // Zerwany nasłuch ma własny, mocniejszy komunikat — bez drugiego paska.
    _offlineTimer?.cancel();
    _offlineTimer = null;
    _offline = false;
    _fromCache = true;
    unawaited(_sub?.cancel());
    _sub = null;
    _failedAttempts++;
    var delay = streamRetryDelay * (1 << math.min(_failedAttempts - 1, 3));
    if (delay > const Duration(minutes: 1)) delay = const Duration(minutes: 1);
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () => _listen(generation));
    notifyListeners();
  }

  /// Składa listę widoczną dla interfejsu: stan ze strumienia, a dla
  /// rozkazów, które według strumienia jeszcze czekają — stan potwierdzony
  /// już odpowiedzią serwera (patrz [_ahead]).
  void _recompute() {
    _orders = [
      for (final o in _raw) o.awaitsAcknowledgement ? (_ahead[o.id] ?? o) : o,
    ];
  }

  /// Wykrywa na widocznej liście odwołania i nowe rozkazy; każde zdarzenie
  /// zgłasza raz.
  void _detect() {
    final now = _now();
    for (final o in _orders) {
      final before = _seenStatus[o.id];
      _seenStatus[o.id] = o.status;
      // Rozkaz przestał czekać — nie ma już czego ponawiać.
      if (!o.awaitsAcknowledgement) _ackErrors.remove(o.id);
      if (o.status != SpecialOrderStatus.revoked) continue;
      if (_dismissedRevocations.contains(o.id) || _revocationNoticeIds.contains(o.id)) continue;
      final revokedAt = o.revokedAt;
      final sawItValid = before != null && before != SpecialOrderStatus.revoked;
      final foundRecent =
          before == null && revokedAt != null && now.difference(revokedAt) <= recentRevocationWindow;
      if (sawItValid || foundRecent) {
        _revocationNoticeIds.add(o.id);
        _events.add(SpecialOrderEvent(SpecialOrderEventKind.revoked, o));
      }
    }
    // „Nowy rozkaz" — najstarszy pierwszy, w kolejności wydania. Zaległy
    // nie daje sygnału: nie jest „nowy", tylko do wyjaśnienia.
    for (final o in pending) {
      if (_isStaleAt(o, now)) continue;
      if (_announced.add(o.id)) _events.add(SpecialOrderEvent(SpecialOrderEventKind.received, o));
    }
  }

  void _reset() {
    _generation++;
    unawaited(_sub?.cancel());
    _sub = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _offlineTimer?.cancel();
    _offlineTimer = null;
    _failedAttempts = 0;
    _uid = null;
    _expectsOrders = false;
    _raw = const [];
    _orders = const [];
    _loading = false;
    _streamError = null;
    _fromCache = false;
    _offline = false;
    _seenStatus.clear();
    _announced.clear();
    _events.clear();
    _revocationNoticeIds.clear();
    _dismissedRevocations = {};
    _ackInFlight.clear();
    _ackErrors.clear();
    _ahead.clear();
  }

  void _notifySoon() {
    scheduleMicrotask(() {
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub?.cancel());
    _retryTimer?.cancel();
    _offlineTimer?.cancel();
    super.dispose();
  }
}
