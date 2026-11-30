import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;

import '../../models/crew_roster.dart';
import '../../models/shift.dart';
import '../../models/special_order.dart';
import '../../services/special_order_sync_service.dart';
import 'special_order_draft.dart';

/// Komunikat o braku połączenia — ten sam na tablicy, w szczegółach rozkazu
/// i w formularzu wydawania.
const kSpecialOrdersOfflineNotice = 'Brak połączenia — stan z pamięci urządzenia, może być nieaktualny';

/// Kody błędów Firestore, przy których transakcja NA PEWNO niczego nie
/// zapisała (odmowa, brak sieci przed wysłaniem, konflikt). Lista jest
/// celowo krótka: wszystko spoza niej traktujemy jak wynik nieznany.
const _certainWriteFailureCodes = {
  'permission-denied',
  'unavailable',
  'unauthenticated',
  'not-found',
  'failed-precondition',
  'invalid-argument',
  'aborted',
  'already-exists',
};

/// Czy po tym błędzie zapisu NIE WIADOMO, czy zapis doszedł do serwera.
///
/// Przekroczony limit czasu (i każdy błąd, którego nie umiemy zaliczyć do
/// pewnych odmów) nie znaczy „nie zapisano": transakcja mogła dojść, a
/// przepadła tylko odpowiedź. Ekran nie może wtedy napisać „rozkaz NIE
/// został wydany/odwołany" — to byłoby zgadywanie w dokumencie
/// bezpieczeństwa ruchu.
bool specialOrderWriteOutcomeUnknown(Object error) {
  if (error is SpecialOrderRevokedException) return false;
  if (error is FirebaseException) return !_certainWriteFailureCodes.contains(error.code);
  return true;
}

/// Nasłuch rozkazów jednego dnia razem z tym, czy lista jest potwierdzona
/// przez serwer.
///
/// Wspólny dla tablicy, szczegółów rozkazu i formularza wydawania, bo
/// wszystkie trzy muszą odróżniać to samo: „serwer mówi, że jest tak" od
/// „tak było, gdy urządzenie ostatnio widziało serwer". Firestore nie zgłasza
/// utraty sieci błędem strumienia — podaje listę z pamięci i milknie — więc
/// jedynym sygnałem jest [SpecialOrdersSnapshot.fromCache].
class DayOrdersWatch {
  DayOrdersWatch(
    this._service,
    this._onChanged, {
    this.serverGrace = const Duration(seconds: 3),
    this.slowAfter = const Duration(seconds: 10),
  });

  final SpecialOrderSyncService _service;
  final void Function() _onChanged;

  /// Ile po założeniu nasłuchu czekamy na odpowiedź serwera, zanim pokażemy
  /// listę z pamięci urządzenia. Każdy nasłuch zaczyna od pamięci, a serwer
  /// dopowiada chwilę później — bez tej zwłoki każde otwarcie ekranu mrugałoby
  /// ostrzeżeniem „Brak połączenia", aż wydający przestałby je czytać.
  final Duration serverGrace;

  /// Po jakim czasie zupełnej ciszy mówimy, że serwer nie odpowiada.
  final Duration slowAfter;

  StreamSubscription<SpecialOrdersSnapshot>? _sub;
  Timer? _graceTimer;
  Timer? _slowTimer;
  SpecialOrdersSnapshot? _heldFromCache;
  bool _serverSeen = false;
  bool _graceOver = false;
  bool _disposed = false;

  /// Dzień (yyyy-MM-dd), którego słuchamy; `null` = nasłuch wyłączony.
  String? date;

  /// Rozkazy dnia. `null` = jeszcze nie wiadomo (trwa pierwsze pobranie)
  /// albo odczyt się nie udał (patrz [error]).
  List<SpecialOrder>? orders;

  /// [orders] pochodzą z pamięci urządzenia, serwer ich nie potwierdził.
  bool fromCache = false;

  Object? error;

  /// Pierwszy odczyt trwa podejrzanie długo — mówimy to, zamiast kręcić
  /// kółkiem bez końca.
  bool slow = false;

  /// Lista potwierdzona przez serwer albo `null`. Do wszystkiego, co nie
  /// może opierać się na pamięci urządzenia (podpowiedź numeru, stwierdzenie
  /// „rozkaz jest wydany", „rozkazu nie ma już w bazie").
  List<SpecialOrder>? get serverOrders => fromCache ? null : orders;

  void _reset() {
    _sub?.cancel();
    _sub = null;
    _graceTimer?.cancel();
    _graceTimer = null;
    _slowTimer?.cancel();
    _slowTimer = null;
    _heldFromCache = null;
    _serverSeen = false;
    _graceOver = false;
    orders = null;
    fromCache = false;
    error = null;
    slow = false;
  }

  /// Zaczyna słuchać dnia [day] od zera — stara lista znika, bo jej stany
  /// mogłyby być już nieprawdziwe. Nie woła [_onChanged]; wywołujący sam
  /// odświeża ekran.
  void watch(String day) {
    if (_disposed) return;
    _reset();
    date = day;
    _graceTimer = Timer(serverGrace, () {
      _graceOver = true;
      final held = _heldFromCache;
      _heldFromCache = null;
      if (held != null && !_serverSeen) _apply(held);
    });
    _slowTimer = Timer(slowAfter, () {
      if (orders == null && error == null) {
        slow = true;
        _onChanged();
      }
    });
    _sub = _service.watchSnapshotsIssuedOn(day).listen(
      (snapshot) {
        if (!snapshot.fromCache) {
          _serverSeen = true;
          _heldFromCache = null;
          _graceTimer?.cancel();
          _apply(snapshot);
        } else if (_serverSeen || _graceOver) {
          // Serwer już raz odpowiedział, a teraz znów mamy listę z pamięci:
          // połączenie przepadło w trakcie — mówimy to od razu.
          _apply(snapshot);
        } else {
          _heldFromCache = snapshot;
        }
      },
      onError: (Object e) {
        // Po błędzie NIE zostawiamy starej listy: „czeka" albo „brak
        // rozkazów" z nieaktualnych danych byłoby gorsze niż jawny błąd.
        _heldFromCache = null;
        _graceTimer?.cancel();
        _slowTimer?.cancel();
        orders = null;
        fromCache = false;
        slow = false;
        error = e;
        _onChanged();
      },
    );
  }

  void _apply(SpecialOrdersSnapshot snapshot) {
    _slowTimer?.cancel();
    orders = snapshot.orders;
    fromCache = snapshot.fromCache;
    error = null;
    slow = false;
    _onChanged();
  }

  /// Ponawia nasłuch tego samego dnia (po błędzie albo długiej ciszy).
  void retry() {
    final day = date;
    if (day != null) watch(day);
  }

  /// Wyłącza nasłuch (np. dzień poprzedni, gdy tablica pokazuje historię).
  void stop() {
    _reset();
    date = null;
  }

  void dispose() {
    _disposed = true;
    _reset();
  }
}

/// Skąd bieżąca płachta drużyn: strumień płachty linii [line] z dnia [date]
/// (yyyy-MM-dd). Domyślnie CrewRosterSyncService.watch; wstrzykiwalne, żeby
/// dało się testować bez Firebase.
typedef CrewRosterWatch = Stream<CrewRoster?> Function({required String line, required String date});

/// Żywe płachty dla listy aktywnych służb — po jednej na parę linia + dzień
/// rozpoczęcia służby. Z nich lista adresatów bierze BIEŻĄCY numer pociągu
/// (patrz [resolveShiftTrain]).
class LiveShiftRosters {
  LiveShiftRosters(this._watch, this._onChanged);

  final CrewRosterWatch _watch;
  final void Function() _onChanged;

  final Map<String, StreamSubscription<CrewRoster?>> _subs = {};
  final Map<String, CrewRoster?> _rosters = {};

  static String _keyOf(Shift shift) => '${shift.lineName}|${shiftRosterDate(shift)}';

  /// Płachta dla służby albo `null` — gdy jej nie ma, nie doszła albo odczyt
  /// się nie udał. `null` nie jest błędem: lista pokaże wtedy numer z
  /// rozpoczęcia służby z dopiskiem „sprawdź".
  CrewRoster? rosterOf(Shift shift) => _rosters[_keyOf(shift)];

  /// Ustawia nasłuchy pod aktualną listę służb: dokłada brakujące, zamyka
  /// te, których żadna służba już nie potrzebuje.
  void track(Iterable<Shift> shifts) {
    final wanted = <String, Shift>{
      for (final s in shifts)
        if (s.lineName.trim().isNotEmpty) _keyOf(s): s,
    };
    for (final key in _subs.keys.toList()) {
      if (!wanted.containsKey(key)) {
        _subs.remove(key)?.cancel();
        _rosters.remove(key);
      }
    }
    for (final entry in wanted.entries) {
      if (_subs.containsKey(entry.key)) continue;
      final key = entry.key;
      try {
        _subs[key] = _watch(line: entry.value.lineName, date: shiftRosterDate(entry.value)).listen(
          (roster) {
            _rosters[key] = roster;
            _onChanged();
          },
          onError: (Object _) {
            // Bez płachty nie udajemy, że znamy bieżący numer.
            _rosters[key] = null;
            _onChanged();
          },
        );
      } catch (_) {
        // Źródło płachty niedostępne (np. Firebase niezainicjalizowany) —
        // zostają numery z rozpoczęcia służby, wyraźnie oznaczone.
      }
    }
  }

  void dispose() {
    for (final sub in _subs.values) {
      sub.cancel();
    }
    _subs.clear();
    _rosters.clear();
  }
}
