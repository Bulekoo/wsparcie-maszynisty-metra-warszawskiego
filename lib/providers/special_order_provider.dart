import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/special_order.dart';
import '../services/auth_service.dart' show AppUser;
import '../services/special_order_sync_service.dart';

/// Co się stało z rozkazem — zdarzenie do JEDNORAZOWEJ reakcji interfejsu
/// (dźwięk, wibracja, powiadomienie). Sam stan (co czeka, co odwołano) jest
/// w [SpecialOrderProvider.pending] i [SpecialOrderProvider.revocationNotices].
enum SpecialOrderEventKind {
  /// Rozkaz czeka na potwierdzenie i ta sesja widzi go pierwszy raz — także
  /// rozkaz zastany przy starcie aplikacji.
  received,

  /// Wydający odwołał rozkaz (czekający albo już potwierdzony).
  revoked,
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
/// Zasada, od której nie ma wyjątków: rozkaz jest „potwierdzony" dopiero,
/// gdy SERWER przyjął zapis. Firestore pokazuje własny, jeszcze niewysłany
/// zapis w strumieniu od razu (kompensacja opóźnień), więc sam strumień
/// potrafi twierdzić „potwierdzony", gdy dyspozytor nic jeszcze nie widzi —
/// dlatego dopóki próba potwierdzenia nie skończyła się sukcesem, rozkaz
/// zostaje tu czekającym, cokolwiek mówi strumień.
class SpecialOrderProvider extends ChangeNotifier {
  SpecialOrderProvider({
    SpecialOrderSyncService? service,
    DateTime Function()? now,
    SpecialOrderNoticeStore? noticeStore,
    this.streamRetryDelay = const Duration(seconds: 10),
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

  String? _uid;
  String _displayName = '';

  /// Rośnie przy każdej zmianie konta — odpowiedzi asynchroniczne z
  /// poprzedniego konta (nasłuch, zapis w toku) są po niej ignorowane.
  int _generation = 0;
  bool _disposed = false;

  StreamSubscription<List<SpecialOrder>>? _sub;
  Timer? _retryTimer;
  int _failedAttempts = 0;

  List<SpecialOrder> _raw = const [];
  List<SpecialOrder> _orders = const [];
  bool _loading = false;
  String? _streamError;

  /// Stan z ostatniej migawki — do wykrycia PRZEJŚCIA w „odwołany".
  final Map<String, SpecialOrderStatus> _seenStatus = {};

  /// Rozkazy, dla których zdarzenie „nowy rozkaz" już poszło.
  final Set<String> _announced = {};
  final List<SpecialOrderEvent> _events = [];

  final List<String> _revocationNoticeIds = [];
  Set<String> _dismissedRevocations = {};

  final Set<String> _ackInFlight = {};
  final Map<String, String> _ackErrors = {};

  /// Próba potwierdzenia poszła, serwer jej (jeszcze) nie przyjął.
  final Set<String> _ackUnconfirmed = {};

  /// Serwer przyjął potwierdzenie, a strumień jeszcze go nie pokazał.
  final Map<String, ({String name, DateTime at})> _ackConfirmed = {};

  bool get isBound => _uid != null;

  String? get boundUid => _uid;

  /// True od podpięcia konta do pierwszej migawki (albo błędu).
  bool get loading => _loading;

  /// Komunikat, gdy nasłuch rozkazów jest zerwany; null, gdy działa.
  String? get streamError => _streamError;

  /// Wszystkie rozkazy adresowane do tej osoby, najnowsze pierwsze.
  List<SpecialOrder> get orders => _orders;

  /// Rozkazy czekające na potwierdzenie, w kolejności WYDANIA (najstarszy
  /// pierwszy) — tak, jak były dyktowane i jak trzeba je czytać.
  List<SpecialOrder> get pending =>
      [for (final o in _orders.reversed) if (o.awaitsAcknowledgement) o];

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
  /// rozkazów, brak konta (wylogowanie) czyści stan. Celowo BEZ pytania o
  /// uprawnienie jazdy — rozkaz jest adresowany do konkretnej osoby i jeśli
  /// wydający ją wskazał, ma go zobaczyć; nasłuch u kogoś, kto rozkazów nie
  /// dostaje, to jedno puste zapytanie.
  void bindUser(AppUser? user) {
    if (user == null || !user.exists || !user.approved) {
      unbind();
    } else {
      bind(user.uid, user.displayName);
    }
  }

  /// Zaczyna słuchać rozkazów konta [uid]. Ponowne wywołanie dla tego
  /// samego konta tylko odświeża nazwisko — wolno wołać przy każdej zmianie
  /// AuthProvider, także w trakcie budowania drzewa (powiadomienie
  /// słuchaczy idzie mikrozadaniem, nie synchronicznie).
  void bind(String uid, String displayName) {
    _displayName = displayName;
    if (uid == _uid) return;
    _reset();
    _uid = uid;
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
  Future<bool> acknowledge(SpecialOrder order) async {
    final id = order.id;
    if (_uid == null || id.isEmpty || _ackInFlight.contains(id)) return false;
    final generation = _generation;
    final name = _displayName;
    final at = _now();
    _ackInFlight.add(id);
    _ackUnconfirmed.add(id);
    _ackErrors.remove(id);
    _recompute();
    notifyListeners();

    var accepted = false;
    String? error;
    try {
      await _service.acknowledge(id, receiverName: name, at: at);
      accepted = true;
      _confirm(generation, id, name, at);
    } catch (e) {
      error = describeSpecialOrderError(e);
      if (e is FirebaseException && e.code == 'permission-denied') {
        // Reguły odrzucają potwierdzenie także wtedy, gdy rozkaz JUŻ nie
        // czeka: wcześniejsza próba (uznana za nieudaną po limicie czasu)
        // jednak doszła albo wydający zdążył rozkaz odwołać. Odrzucenie
        // znaczy, że serwer odpowiada, więc pytamy go o stan faktyczny,
        // zamiast pokazywać mylące „brak uprawnień".
        final actual = await _fetch(id);
        if (actual != null && actual.status == SpecialOrderStatus.acknowledged) {
          accepted = true;
          error = null;
          _confirm(generation, id, actual.acknowledgedByName, actual.acknowledgedAt ?? at);
        } else if (actual != null && actual.status == SpecialOrderStatus.revoked) {
          // Odwołanie pokaże się samo ze strumienia — bez błędu potwierdzenia.
          error = null;
          if (generation == _generation) _ackUnconfirmed.remove(id);
        }
      }
    }
    if (generation != _generation || _disposed) return false;
    _ackInFlight.remove(id);
    if (error != null) _ackErrors[id] = error;
    _recompute();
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

  void _confirm(int generation, String id, String name, DateTime at) {
    if (generation != _generation) return;
    _ackUnconfirmed.remove(id);
    _ackConfirmed[id] = (name: name, at: at);
  }

  Future<SpecialOrder?> _fetch(String id) async {
    try {
      return await _service.get(id).timeout(specialOrderWriteTimeout);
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
    _sub = _service.watchForRecipient(uid).listen(
      (orders) {
        if (generation != _generation) return;
        _onSnapshot(orders);
      },
      onError: (Object e, StackTrace st) {
        if (generation != _generation) return;
        _onStreamError(e, generation);
      },
    );
  }

  void _onSnapshot(List<SpecialOrder> orders) {
    _loading = false;
    _streamError = null;
    _failedAttempts = 0;
    _raw = orders;
    final now = _now();
    for (final o in orders) {
      final before = _seenStatus[o.id];
      _seenStatus[o.id] = o.status;
      if (o.status == SpecialOrderStatus.acknowledged && !_ackUnconfirmed.contains(o.id)) {
        // Strumień dogonił potwierdzenie przyjęte przez serwer.
        _ackConfirmed.remove(o.id);
      }
      if (o.status != SpecialOrderStatus.revoked) continue;
      // Odwołanie kończy sprawę potwierdzenia — nie ma już czego ponawiać.
      _ackUnconfirmed.remove(o.id);
      _ackConfirmed.remove(o.id);
      _ackErrors.remove(o.id);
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
    _recompute();
    // „Nowy rozkaz" liczymy po stanie WIDOCZNYM dla maszynisty (po
    // _recompute), najstarszy pierwszy — w kolejności wydania.
    for (final o in pending) {
      if (_announced.add(o.id)) _events.add(SpecialOrderEvent(SpecialOrderEventKind.received, o));
    }
    notifyListeners();
  }

  void _onStreamError(Object error, int generation) {
    debugPrint('Nasłuch rozkazów szczególnych zerwany: $error');
    _loading = false;
    _streamError = error is FirebaseException && error.code == 'permission-denied'
        ? 'Brak dostępu do rozkazów szczególnych dla tego konta.'
        : 'Nie udało się połączyć z listą rozkazów szczególnych.';
    unawaited(_sub?.cancel());
    _sub = null;
    _failedAttempts++;
    var delay = streamRetryDelay * (1 << math.min(_failedAttempts - 1, 3));
    if (delay > const Duration(minutes: 1)) delay = const Duration(minutes: 1);
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () => _listen(generation));
    notifyListeners();
  }

  /// Składa listę widoczną dla interfejsu: strumień + to, co wiemy o
  /// własnych próbach potwierdzenia (patrz opis klasy).
  void _recompute() {
    _orders = [
      for (final o in _raw)
        if (o.status == SpecialOrderStatus.acknowledged && _ackUnconfirmed.contains(o.id))
          _withAcknowledgement(o, SpecialOrderStatus.issued, '', null)
        else if (o.status == SpecialOrderStatus.issued && _ackConfirmed[o.id] != null)
          _withAcknowledgement(o, SpecialOrderStatus.acknowledged, _ackConfirmed[o.id]!.name, _ackConfirmed[o.id]!.at)
        else
          o,
    ];
  }

  static SpecialOrder _withAcknowledgement(SpecialOrder o, SpecialOrderStatus status, String name, DateTime? at) =>
      SpecialOrder(
        id: o.id,
        kind: o.kind,
        templateVersion: o.templateVersion,
        place: o.place,
        station: o.station,
        number: o.number,
        trainLabel: o.trainLabel,
        orderDate: o.orderDate,
        clauses: o.clauses,
        issuedByUid: o.issuedByUid,
        issuedByName: o.issuedByName,
        issuedAt: o.issuedAt,
        relayedByName: o.relayedByName,
        relayedAt: o.relayedAt,
        recipientUid: o.recipientUid,
        recipientName: o.recipientName,
        status: status,
        acknowledgedByName: name,
        acknowledgedAt: at,
        revokedByUid: o.revokedByUid,
        revokedByName: o.revokedByName,
        revokedAt: o.revokedAt,
        revokeReason: o.revokeReason,
      );

  void _reset() {
    _generation++;
    unawaited(_sub?.cancel());
    _sub = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _failedAttempts = 0;
    _uid = null;
    _raw = const [];
    _orders = const [];
    _loading = false;
    _streamError = null;
    _seenStatus.clear();
    _announced.clear();
    _events.clear();
    _revocationNoticeIds.clear();
    _dismissedRevocations = {};
    _ackInFlight.clear();
    _ackErrors.clear();
    _ackUnconfirmed.clear();
    _ackConfirmed.clear();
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
    super.dispose();
  }
}
