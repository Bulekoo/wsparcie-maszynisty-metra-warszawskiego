import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/material.dart';

import '../data/repositories/shift_repository.dart';
import '../models/capability.dart';
import '../models/shift.dart';
import '../models/special_order.dart';
import '../models/special_order_template.dart';
import '../services/auth_service.dart';
import '../services/crew_roster_sync_service.dart';
import '../services/special_order_sync_service.dart';
import '../widgets/special_order_document.dart';
import '../widgets/special_order_form/active_shift_picker.dart';
import '../widgets/special_order_form/day_orders_watch.dart';
import '../widgets/special_order_form/order_clause_editor.dart';
import '../widgets/special_order_form/order_field_input.dart';
import '../widgets/special_order_form/special_order_draft.dart';
import 'special_orders_board_screen.dart';

/// Ile czekamy na listę aktywnych służb i na odczyt „czy rozkaz jest na
/// serwerze". Odczyt bez sieci potrafi milczeć — po tym czasie mówimy, że
/// odpowiedzi nie ma, i dajemy ponowić.
const _readTimeout = Duration(seconds: 12);

/// Co ile formularz patrzy na zegar: data rozkazu, podpowiedź numeru i
/// ostrzeżenie o zajętym numerze dotyczą dnia z CHWILI WYDANIA, a formularz
/// bywa otwarty przez północ.
const _clockCheck = Duration(seconds: 20);

/// Co wydający zatwierdził w podsumowaniu: dzień, odcisk treści (bez godziny
/// wydania) i służba adresata.
typedef _Reviewed = ({String date, String fingerprint, String? shiftId});

/// Wydawanie rozkazu szczególnego „S" albo „O".
///
/// Dyspozytor (albo dyżurny stacji) dyktuje rozkaz przez radio i składa go
/// tutaj z ustalonego wzoru: zaznacza punkty, uzupełnia pola, wskazuje pociąg
/// z listy aktywnych służb. Ekran nie zna brzmienia punktów — bierze je ze
/// wzoru — a podgląd pokazuje dokładnie ten dokument, który zobaczy i
/// potwierdzi maszynista.
class SpecialOrderIssueScreen extends StatefulWidget {
  final SpecialOrderSyncService? service;

  /// Skąd lista aktywnych służb (pociąg i adresat).
  final ShiftRepository? shiftRepository;

  /// Zalogowany wydający („Wydał"); domyślnie konto z AuthProvider.
  final AppUser? issuer;
  final DateTime Function()? now;

  /// „Wydaj taki sam innemu pociągowi": treść i miejsce z tego rozkazu,
  /// numer z podpowiedzi, adresat do wybrania.
  final SpecialOrder? copyFrom;

  /// Oznaczenie miejsca wybrane z góry (np. tablica przefiltrowana do M2).
  /// Bez niego — i bez [copyFrom] — wydający MUSI wybrać miejsce sam: nie
  /// ma wartości domyślnej, bo od miejsca zależą numeracja i lista pociągów.
  final SpecialOrderPlace? initialPlace;

  /// Skąd żywa płachta drużyn (bieżący numer pociągu adresata); domyślnie
  /// CrewRosterSyncService.watch.
  final CrewRosterWatch? rosterWatch;

  const SpecialOrderIssueScreen({
    super.key,
    this.service,
    this.shiftRepository,
    this.issuer,
    this.now,
    this.copyFrom,
    this.initialPlace,
    this.rosterWatch,
  });

  @override
  State<SpecialOrderIssueScreen> createState() => _SpecialOrderIssueScreenState();
}

class _SpecialOrderIssueScreenState extends State<SpecialOrderIssueScreen> {
  late final SpecialOrderSyncService _service = widget.service ?? SpecialOrderSyncService();
  late final ShiftRepository _shiftRepository = widget.shiftRepository ?? ShiftRepository();
  late final SpecialOrderDraft _draft;
  late final DayOrdersWatch _day = DayOrdersWatch(_service, _onDayOrders);
  late final LiveShiftRosters _rosters =
      LiveShiftRosters(widget.rosterWatch ?? CrewRosterSyncService().watch, _onRosters);

  final _numberController = TextEditingController();
  final _trainController = TextEditingController();
  final _scrollController = ScrollController();
  final _problemsKey = GlobalKey();
  Timer? _clock;

  /// Wydający sam wpisał numer — podpowiedź już go nie nadpisuje.
  bool _numberTouched = false;

  /// Podsumowanie „Wydać rozkaz?" jest otwarte albo trwa zapis: CAŁA treść
  /// jest zamrożona — numer, pociąg i adresat. Wydający zatwierdza to, co
  /// widzi w oknie, a okno to osobna trasa, która się nie przebudowuje; gdyby
  /// w tym czasie podpowiedź numeru, zmiana płachty albo odświeżenie listy
  /// służb podmieniły „dla pociągu", maszynista dostałby inny rozkaz niż ten,
  /// który zatwierdzono. Po „Wróć do formularza" albo po pewnym błędzie
  /// formularz znów idzie za podpowiedziami.
  bool _reviewing = false;

  /// Wydający poprawił „dla pociągu" — numer z płachty już go nie nadpisuje.
  bool _trainTouched = false;

  List<Shift>? _shifts;
  String? _shiftsError;
  bool _shiftsLoading = false;
  DateTime? _shiftsLoadedAt;
  int _shiftsRequest = 0;
  String? _selectedShiftId;
  String? _selectedUid;

  bool _showErrors = false;

  /// Trwa zapis albo sprawdzanie jego wyniku — formularz zablokowany.
  bool _busy = false;
  String _busyLabel = 'Wydaję rozkaz…';

  /// Blokady wielokrotnego wywołania (podwójne dotknięcie „Wydaj" albo
  /// „Ponów" w chwili, gdy poprzednie wywołanie jeszcze nie ustawiło [_busy]).
  bool _submitting = false;
  bool _issuing = false;

  /// Komunikat po nieudanej próbie wydania.
  String? _issueError;

  /// Ostatnia próba skończyła się tak, że NIE WIADOMO, czy rozkaz jest na
  /// serwerze (przekroczony limit czasu). Dopóki tak jest, treść, adresat i
  /// numer są zablokowane: ponowienie pod tym samym [_attemptId] jest
  /// bezpieczne tylko dla tej samej treści.
  bool _outcomeUnknown = false;

  /// Stałe id rozkazu dla bieżącej treści ([_attemptFingerprint]). Ponowne
  /// wydanie pod tym id nie utworzy drugiego egzemplarza (patrz
  /// SpecialOrderSyncService.issue); inna treść dostaje nowe id.
  String? _attemptId;
  String? _attemptFingerprint;
  SpecialOrder? _attemptOrder;

  /// Wszystkie id, pod którymi ten ekran próbował wydać rozkaz. Limit czasu
  /// po stronie aplikacji nie przerywa transakcji (na webie ponawia się ona
  /// dalej i może dojść po minutach), a błąd uznany za pewny bywa po
  /// zatwierdzonym zapisie — dlatego do wyjścia z ekranu pilnujemy w stanie
  /// serwera KAŻDEJ wcześniejszej próby, nie tylko tej z nieznanym wynikiem.
  final Set<String> _attemptIds = {};

  /// Serwer pokazał rozkaz o id jednej z prób ([_attemptIds]).
  SpecialOrder? _confirmedIssued;

  DateTime _now() => (widget.now ?? DateTime.now)();
  String get _todayKey => SpecialOrder.dateKey(_now());

  /// Treść, adresat i numer są nie do ruszenia.
  bool get _locked => _busy || _outcomeUnknown || _confirmedIssued != null;

  /// Nic nie może podmienić treści: zablokowana ([_locked]) albo właśnie
  /// zatwierdzana ([_reviewing]).
  bool get _frozen => _locked || _reviewing;

  @override
  void initState() {
    super.initState();
    final source = widget.copyFrom;
    _draft = source != null ? SpecialOrderDraft.copyOf(source) : SpecialOrderDraft();
    final initialPlace = widget.initialPlace;
    if (initialPlace != null) _draft.place = initialPlace;
    _day.watch(_todayKey);
    _shiftsLoading = true;
    _loadShifts();
    _clock = Timer.periodic(_clockCheck, (_) => _onClock());
  }

  @override
  void dispose() {
    _clock?.cancel();
    _day.dispose();
    _rosters.dispose();
    _numberController.dispose();
    _trainController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------- dane

  void _onDayOrders() {
    if (!mounted) return;
    setState(() {
      // Rozkaz o id którejś z prób pojawił się w stanie serwera — zapis
      // jednak doszedł (po limicie czasu, a nawet po błędzie uznanym za
      // pewny). „Nie wiadomo" ani „NIE został wydany" nie są już prawdą.
      // Lista z pamięci urządzenia nie jest tu dowodem. W trakcie zapisu
      // czekamy na jego wynik — dopiero on mówi, co pokazać.
      final server = _day.serverOrders;
      if (!_busy && _confirmedIssued == null && server != null && _attemptIds.isNotEmpty) {
        for (final o in server) {
          if (_attemptIds.contains(o.id)) {
            _confirmedIssued = o;
            _outcomeUnknown = false;
            _issueError = null;
            break;
          }
        }
      }
      _applyNumberSuggestion();
    });
  }

  void _onRosters() {
    if (!mounted) return;
    setState(_followTrainSuggestion);
  }

  void _onClock() {
    if (!mounted) return;
    setState(_followDay);
  }

  /// Nowa doba: podpowiedź numeru i ostrzeżenie o zajętym numerze muszą
  /// patrzeć na rozkazy z dnia, którego datę dostanie rozkaz. Nie w trakcie
  /// podsumowania, zapisu ani przy nieznanym wyniku — wtedy słuchamy dnia, w
  /// którym rozkaz mógł zostać wydany. Zwraca `true`, gdy przepięło nasłuch.
  bool _followDay() {
    final today = _todayKey;
    if (today == _day.date || _frozen) return false;
    _day.watch(today);
    _applyNumberSuggestion();
    return true;
  }

  /// Kolejny numer z listy dnia potwierdzonej przez serwer; `null`, gdy jej
  /// nie ma (brak miejsca, brak połączenia, błąd, inny dzień). Z pamięci
  /// urządzenia nie liczymy: mogło już być wydanych więcej rozkazów.
  String? get _suggestedNumber {
    final place = _draft.place;
    final orders = _day.serverOrders;
    if (place == null || orders == null || _day.date != _todayKey) return null;
    return suggestNextOrderNumber(orders, kind: _draft.kind, place: place);
  }

  /// Podpowiada numer, dopóki wydający nie wpisał własnego. Bez podpowiedzi
  /// pole zostaje PUSTE — „1" na ślepo wyglądałoby jak prawdziwa podpowiedź.
  void _applyNumberSuggestion() {
    if (_numberTouched || _frozen) return;
    final suggestion = _suggestedNumber ?? '';
    if (_numberController.text != suggestion) _numberController.text = suggestion;
    _draft.number = suggestion;
  }

  Future<void> _loadShifts() async {
    final request = ++_shiftsRequest;
    if (!_shiftsLoading) {
      setState(() {
        _shiftsLoading = true;
        _shiftsError = null;
      });
    }
    try {
      // Z serwera: lista „z pamięci" mogłaby pokazać maszynistę, który
      // skończył służbę kwadrans temu, jako adresata.
      final shifts = await _shiftRepository.getAllActiveShifts(fromServer: true).timeout(_readTimeout);
      if (!mounted || request != _shiftsRequest) return;
      setState(() {
        _shifts = shifts;
        _shiftsError = null;
        _shiftsLoading = false;
        _shiftsLoadedAt = _now();
        _rosters.track(shifts);
        _keepSelectionIfStillValid();
      });
    } catch (_) {
      if (!mounted || request != _shiftsRequest) return;
      setState(() {
        _shifts = null;
        _shiftsLoading = false;
        _shiftsError = 'Nie udało się wczytać aktywnych służb z serwera (brak sieci albo uprawnień). '
            'Bez tej listy nie można wskazać adresata, więc rozkazu nie da się wydać.';
        // W trakcie podsumowania adresata nie zdejmujemy po cichu — zapis i
        // tak sprawdzi jego służbę z serwerem i bez odpowiedzi nie wyjdzie.
        if (!_frozen) _clearRecipient();
      });
    }
  }

  List<OrderRecipientCandidate>? get _candidates {
    final shifts = _shifts;
    final place = _draft.place;
    if (shifts == null || place == null) return null;
    return orderRecipientCandidates(shifts, place, rosterOf: _rosters.rosterOf);
  }

  OrderRecipientCandidate? get _selectedCandidate {
    final id = _selectedShiftId;
    if (id == null) return null;
    for (final c in _candidates ?? const <OrderRecipientCandidate>[]) {
      if (c.shift.id == id && c.shift.uid == _selectedUid) return c;
    }
    return null;
  }

  /// Adresat zostaje tylko wtedy, gdy jego służba nadal jest na liście dla
  /// wybranego miejsca — po zmianie linii albo odświeżeniu nie może wisieć
  /// maszynista, którego już tam nie ma. W trakcie podsumowania nic nie
  /// zmienia (patrz [_reviewing]); zniknięcie adresata wychwyci wtedy zapis.
  void _keepSelectionIfStillValid() {
    if (_selectedShiftId == null || _frozen) return;
    final candidate = _selectedCandidate;
    if (candidate == null) {
      _clearRecipient();
    } else {
      _draft.setRecipient(candidate.shift);
      _followTrainSuggestion();
    }
  }

  void _clearRecipient() {
    _selectedShiftId = null;
    _selectedUid = null;
    _draft.clearRecipient();
  }

  /// „Dla pociągu" idzie za bieżącym numerem z płachty, dopóki wydający go
  /// nie poprawił — instruktor mógł właśnie zmienić numer pociągu.
  void _followTrainSuggestion() {
    final candidate = _selectedCandidate;
    if (candidate == null || _trainTouched || _frozen) return;
    if (_draft.trainLabel == candidate.trainLabel) return;
    _trainController.text = candidate.trainLabel;
    _draft.trainLabel = candidate.trainLabel;
  }

  /// Po „Wróć do formularza" albo pewnym błędzie: to, co przyszło w czasie
  /// zamrożenia (nowa płachta, odświeżona lista służb, nowy dzień, nowy
  /// numer), trafia teraz do formularza — na oczach wydającego.
  void _catchUpAfterReview() {
    _followDay();
    _keepSelectionIfStillValid();
    _applyNumberSuggestion();
  }

  void _pickShift(OrderRecipientCandidate candidate) {
    if (_frozen) return;
    setState(() {
      _selectedShiftId = candidate.shift.id;
      _selectedUid = candidate.shift.uid;
      _draft.setRecipient(candidate.shift);
      _trainTouched = false;
      _trainController.text = candidate.trainLabel;
      _draft.trainLabel = candidate.trainLabel;
    });
  }

  void _setKind(SpecialOrderKind kind) {
    if (kind == _draft.kind || _frozen) return;
    setState(() {
      _draft.kind = kind;
      _applyNumberSuggestion();
    });
  }

  void _setPlace(SpecialOrderPlace place) {
    if (place == _draft.place || _frozen) return;
    setState(() {
      _draft.place = place;
      _keepSelectionIfStillValid();
      _applyNumberSuggestion();
    });
  }

  /// Numer wpisany w formularzu jest już dziś zajęty przez rozkaz tego
  /// samego rodzaju i miejsca — ostrzeżenie, nie blokada (numerację prowadzi
  /// wydający). Lista z pamięci urządzenia też się liczy: rozkaz, który tam
  /// jest, na pewno był wydany.
  bool get _numberAlreadyUsed {
    final number = _draft.number.trim();
    final place = _draft.place;
    if (number.isEmpty || place == null || _day.date != _todayKey) return false;
    return (_day.orders ?? const <SpecialOrder>[]).any(
      (o) => o.id != _attemptId && o.kind == _draft.kind && o.place == place && o.number.trim() == number,
    );
  }

  // ---------------------------------------------------------------- wydanie

  Future<void> _submit(AppUser issuer) async {
    if (_submitting || _frozen) return;
    // Północ mogła minąć przed najbliższym spojrzeniem na zegar: formularz
    // słucha jeszcze wczorajszych rozkazów, a numer w polu pochodzi z
    // wczorajszej listy. Rozkaz dostałby dzisiejszą datę z cudzym numerem,
    // a ostrzeżenie o zajętym numerze by milczało — więc zatrzymujemy.
    if (_day.date != _todayKey) {
      setState(() {
        _followDay();
        _issueError = 'Rozkaz NIE został wydany: minęła północ, a numer i lista rozkazów dotyczyły poprzedniej '
            'doby. Sprawdź numer i wydaj ponownie.';
      });
      return;
    }
    final problems = _draft.validate();
    if (!problems.isEmpty) {
      setState(() {
        _showErrors = true;
        _issueError = null;
      });
      // Zbiorcza lista braków jest nad przyciskiem — przewijamy do niej, bo
      // przy długim formularzu mogła zostać poza ekranem.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _problemsKey.currentContext;
        if (target != null && mounted) {
          Scrollable.ensureVisible(target, alignment: 0.1, duration: const Duration(milliseconds: 200));
        }
      });
      return;
    }
    final candidate = _selectedCandidate;
    final now = _now();
    // Odcisk tego, co wydający zobaczy w podsumowaniu. Zapis porównuje z nim
    // rozkaz, który faktycznie wysyła — rozjazd znaczy, że zatwierdzono coś
    // innego, i rozkaz nie wychodzi.
    final reviewed = (
      date: SpecialOrder.dateKey(now),
      fingerprint: _fingerprint(
        _draft.build(issuedByUid: issuer.uid, issuedByName: specialOrderIssuerName(issuer), now: now),
      ),
      shiftId: candidate?.shift.id,
    );
    _submitting = true;
    setState(() => _reviewing = true);
    final bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => _ConfirmIssueDialog(
          draft: _draft,
          candidate: candidate,
          numberAlreadyUsed: _numberAlreadyUsed,
          date: now,
        ),
      );
    } finally {
      _submitting = false;
    }
    if (!mounted) return;
    if (confirmed != true || _confirmedIssued != null) {
      // „Wróć do formularza" albo w tym czasie serwer pokazał rozkaz z
      // wcześniejszej próby (wtedy formularz i tak jest zablokowany).
      setState(() {
        _reviewing = false;
        _catchUpAfterReview();
      });
      return;
    }
    await _issue(issuer, reviewed: reviewed);
  }

  /// [reviewed] — co wydający zatwierdził w podsumowaniu (dzień, odcisk
  /// treści, służba adresata); [retry] — ponowienie po nieznanym wyniku
  /// (serwer potwierdził już, że rozkazu o [_attemptId] nie ma).
  Future<void> _issue(AppUser issuer, {_Reviewed? reviewed, bool retry = false}) async {
    if (_issuing) return;
    _issuing = true;
    try {
      await _issueOnce(issuer, reviewed: reviewed, retry: retry);
    } finally {
      _issuing = false;
    }
  }

  /// Błąd, po którym NA PEWNO nic nie zostało zapisane: formularz wraca do
  /// edycji, numer niewpisany ręcznie znów idzie za podpowiedzią.
  void _failCertain(String message, {bool showErrors = false}) {
    setState(() {
      _busy = false;
      _outcomeUnknown = false;
      _reviewing = false;
      _issueError = message;
      if (showErrors) _showErrors = true;
      _catchUpAfterReview();
    });
    // „Pewny" błąd zapisu bywa po zatwierdzonym commicie — jeśli serwer już
    // pokazał rozkaz o id tej próby, formularz od razu to powie.
    _onDayOrders();
  }

  /// Ponowienie po nieznanym wyniku nie poszło. Wynik PIERWSZEJ próby jest
  /// nadal nieznany — transakcja mogła jeszcze dojść (patrz [_attemptIds]),
  /// więc formularz zostaje zablokowany i nie mówi „NIE został wydany".
  void _stillUnknown(String why) {
    setState(() {
      _busy = false;
      _outcomeUnknown = true;
      _issueError = 'Ponowienie nie zostało wysłane: $why Pierwsza próba mogła jeszcze dotrzeć do serwera — '
          'nadal nie wiadomo, czy rozkaz został wydany. Sprawdź ponownie albo sprawdź tablicę rozkazów.';
    });
    _onDayOrders();
  }

  Future<void> _issueOnce(AppUser issuer, {_Reviewed? reviewed, required bool retry}) async {
    final candidate = _selectedCandidate;
    if (candidate == null) {
      // Lista służb odświeżyła się w trakcie podsumowania i adresata na niej
      // już nie ma. Nie wychodzimy po cichu — wydający musi wiedzieć, że
      // rozkaz nie poszedł.
      if (retry) {
        _stillUnknown('adresata nie ma już na liście aktywnych służb.');
        return;
      }
      _clearRecipient();
      _failCertain(
        _shifts == null
            ? 'Rozkaz NIE został wydany: lista aktywnych służb nie odświeżyła się (brak sieci?). '
                'Wczytaj ją ponownie i wybierz pociąg.'
            : 'Rozkaz NIE został wydany: wybrany pociąg zniknął z listy aktywnych służb (lista się odświeżyła). '
                'Wybierz pociąg ponownie.',
        showErrors: true,
      );
      return;
    }

    // Godzina wydania i data z zegara w chwili wydania, nie otwarcia ekranu.
    final order = _draft.build(issuedByUid: issuer.uid, issuedByName: specialOrderIssuerName(issuer), now: _now());
    final previous = _attemptOrder;
    final dayChanged = (reviewed != null && order.orderDate != reviewed.date) ||
        (retry && previous != null && order.orderDate != previous.orderDate);
    if (dayChanged) {
      if (retry) {
        // Nasłuchu NIE przepinamy — pilnujemy dnia, w którym pierwsza próba
        // mogła zostać zapisana.
        _stillUnknown('minęła północ, a ponowienie dostałoby datę nowej doby.');
        return;
      }
      // Numer i ostrzeżenia dotyczyły poprzedniej doby; rozkaz z nową datą
      // to inny dokument — wydający musi go zatwierdzić od nowa.
      _failCertain(
        'Rozkaz NIE został wydany: minęła północ, a numer i data dotyczyły poprzedniej doby. '
        'Sprawdź numer i wydaj ponownie.',
      );
      return;
    }

    final fingerprint = _fingerprint(order);
    if (reviewed != null && (fingerprint != reviewed.fingerprint || candidate.shift.id != reviewed.shiftId)) {
      // Druga zapora obok [_reviewing]: wysyłamy wyłącznie to, co wydający
      // zobaczył i zatwierdził w podsumowaniu.
      _failCertain(
        'Rozkaz NIE został wydany: pociąg, adresat albo treść zmieniły się w trakcie podsumowania — '
        'sprawdź formularz i zatwierdź ponownie.',
      );
      return;
    }
    if (retry) {
      // Ponowienie wolno wysłać WYŁĄCZNIE pod tym samym id i z tą samą
      // treścią — inaczej mogłyby powstać dwa różne egzemplarze.
      if (_attemptId == null || fingerprint != _attemptFingerprint) {
        _stillUnknown('treść formularza różni się od wysłanej wcześniej.');
        return;
      }
    } else if (_attemptId == null || fingerprint != _attemptFingerprint) {
      _attemptId = _service.newOrderId();
      _attemptFingerprint = fingerprint;
    }
    final id = _attemptId!;
    _attemptIds.add(id);
    _attemptOrder = order;

    setState(() {
      _busy = true;
      _busyLabel = 'Sprawdzam służbę adresata…';
      _issueError = null;
    });

    // Lista służb mogła się zestarzeć, gdy wydający wypełniał formularz:
    // maszynista, który skończył służbę, rozkazu już nie zobaczy. Sprawdzamy
    // z serwera tuż przed zapisem, a gdy się nie da — nie wydajemy na ślepo.
    final List<Shift> active;
    try {
      active = await _shiftRepository.getAllActiveShifts(fromServer: true).timeout(_readTimeout);
    } catch (_) {
      if (!mounted) return;
      if (retry) {
        _stillUnknown('nie udało się sprawdzić z serwerem, czy służba adresata nadal trwa (brak sieci?).');
        return;
      }
      _failCertain(
        'Rozkaz NIE został wydany: nie udało się sprawdzić z serwerem, czy służba adresata nadal trwa '
        '(brak sieci?).',
      );
      return;
    }
    if (!mounted) return;
    final shift = candidate.shift;
    if (!active.any((s) => s.id == shift.id && s.uid == shift.uid)) {
      if (retry) {
        _stillUnknown('${shift.driverName} zakończył służbę.');
        return;
      }
      setState(() {
        _shifts = active;
        _shiftsLoadedAt = _now();
        _rosters.track(active);
        _clearRecipient();
      });
      _failCertain(
        'Rozkaz NIE został wydany: ${shift.driverName} zakończył służbę. Wybierz pociąg ponownie.',
        showErrors: true,
      );
      return;
    }

    setState(() => _busyLabel = 'Wydaję rozkaz…');
    final String issuedId;
    try {
      issuedId = await _service.issue(order, id: id);
    } catch (e) {
      if (!mounted) return;
      if (!specialOrderWriteOutcomeUnknown(e)) {
        if (retry) {
          _stillUnknown(describeSpecialOrderError(e));
          return;
        }
        _failCertain('Rozkaz NIE został wydany. ${describeSpecialOrderError(e)}');
        return;
      }
      setState(() {
        _busy = false;
        _outcomeUnknown = true;
        _issueError = _unknownDetail(e);
      });
      // Serwer mógł już pokazać rozkaz w nasłuchu dnia, zanim przyszedł błąd.
      _onDayOrders();
      return;
    }
    if (!mounted) return;
    var shown = SpecialOrder.fromFirestore(issuedId, order.toFirestore());
    if (retry) {
      // Ponowienie mogło trafić na dokument zapisany przez pierwszą próbę —
      // wtedy nic nie zapisało, a na serwerze jest PIERWOTNY rozkaz (z jego
      // godziną wydania). Szczegóły mają od razu pokazać tamten.
      setState(() => _busyLabel = 'Wczytuję wydany rozkaz…');
      try {
        shown = await _service.get(issuedId, fromServer: true).timeout(_readTimeout) ?? shown;
      } catch (_) {
        // Szczegóły i tak przejdą na stan serwera z nasłuchu.
      }
      if (!mounted) return;
    }
    _openIssued(shown, issuer);
  }

  /// Czym różni się ta treść od poprzedniej próby. Bez godziny wydania —
  /// ponowienie tej samej treści chwilę później to nadal ten sam rozkaz.
  static String _fingerprint(SpecialOrder order) => (order.toFirestore()..remove('issuedAt')).toString();

  static String _unknownDetail(Object error) {
    final timeout = error is TimeoutException || (error is FirebaseException && error.code == 'deadline-exceeded');
    if (timeout) {
      return 'Serwer nie odpowiedział w wyznaczonym czasie (brak sieci?) — zapis mógł dojść albo nie.';
    }
    final what = error is FirebaseException ? error.code : '$error';
    return 'Nieoczekiwany błąd zapisu ($what) — zapis mógł dojść albo nie.';
  }

  /// „Sprawdź i ponów" po nieznanym wyniku: najpierw stan z serwera (z
  /// pominięciem pamięci urządzenia), dopiero gdy rozkazu tam nie ma —
  /// wydanie pod TYM SAMYM id.
  Future<void> _checkAndRetry(AppUser issuer) async {
    final id = _attemptId;
    if (_busy || !_outcomeUnknown || id == null) return;
    setState(() {
      _busy = true;
      _busyLabel = 'Sprawdzam na serwerze…';
    });
    final SpecialOrder? found;
    try {
      found = await _service.get(id, fromServer: true).timeout(_readTimeout);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _issueError = 'Nie udało się sprawdzić na serwerze (brak sieci?). Nadal nie wiadomo, czy rozkaz dotarł — '
            'spróbuj ponownie albo sprawdź tablicę rozkazów.';
      });
      // Nasłuch dnia mógł w tym czasie podać stan serwera z tym rozkazem —
      // zdarzenia w trakcie sprawdzania były pomijane, a kolejne może nie
      // nadejść.
      _onDayOrders();
      return;
    }
    if (!mounted) return;
    if (found != null) {
      _openIssued(found, issuer, announce: true);
      return;
    }
    await _issue(issuer, retry: true);
  }

  void _openIssued(SpecialOrder order, AppUser issuer, {bool announce = false}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Zamiast formularza — szczegóły wydanego rozkazu („Czeka na
    // potwierdzenie"), na żywo ze stanu serwera.
    Navigator.of(context).pushReplacement(_detailRoute(order, issuer));
    if (announce) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            'Rozkaz ${specialOrderLabel(order)} został wydany — serwer go ma.',
            style: const TextStyle(fontSize: 16),
          ),
        ),
      );
    }
  }

  Route<void> _detailRoute(SpecialOrder order, AppUser issuer) => specialOrderDetailRoute(
        order: order,
        service: _service,
        shiftRepository: widget.shiftRepository,
        issuer: issuer,
        now: widget.now,
        rosterWatch: widget.rosterWatch,
      );

  // ---------------------------------------------------------------- wyjście

  Future<bool> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => _ExitDialog(
        title: 'Porzucić niewydany rozkaz?',
        // Po odrzuconej próbie wydania (błąd uznany za pewny) zostawiamy
        // ślad: odmowa sieci bywa po zatwierdzonym zapisie, a po wyjściu ten
        // ekran przestaje pilnować stanu serwera.
        text: _attemptIds.isEmpty
            ? 'Zaznaczone punkty i wpisane pola przepadną. Rozkaz nie został wydany.'
            : 'Zaznaczone punkty i wpisane pola przepadną. Serwer odrzucił próbę wydania — zanim wydasz '
                'rozkaz od nowa, rzuć okiem na tablicę rozkazów.',
        leaveLabel: 'Porzuć',
      ),
    );
    return discard == true;
  }

  Future<bool> _confirmLeaveUnknown() async {
    final attempt = _attemptOrder;
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => _ExitDialog(
        title: 'Rozkaz mógł zostać wydany',
        text: 'Nie wiadomo, czy rozkaz${attempt == null ? '' : ' ${specialOrderLabel(attempt)}'} został wydany — '
            'zapis mógł dojść do serwera, także dopiero za kilka minut, gdy wróci sieć. Po wyjściu sprawdź '
            'tablicę rozkazów (i zajrzyj na nią jeszcze raz po chwili), zanim wydasz go ponownie, żeby '
            'maszynista nie dostał dwóch egzemplarzy.',
        leaveLabel: 'Wyjdź mimo to',
      ),
    );
    return leave == true;
  }

  @override
  Widget build(BuildContext context) {
    final issuer = resolveSpecialOrderIssuer(context, widget.issuer);
    final allowed = issuer != null && issuer.can(Capability.issueSpecialOrders);
    return PopScope(
      // Przypadkowe „wstecz" w połowie dyktowania nie może skasować treści;
      // w trakcie zapisu nie wolno wyjść, nie znając jego wyniku; przy
      // wyniku nieznanym wyjście ostrzega, że rozkaz mógł zostać wydany.
      canPop: !_busy && !_outcomeUnknown && (_confirmedIssued != null || !_draft.hasContent),
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_busy) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            const SnackBar(
              content: Text('Trwa zapis rozkazu — poczekaj na odpowiedź serwera.', style: TextStyle(fontSize: 16)),
            ),
          );
          return;
        }
        final navigator = Navigator.of(context);
        final leave = _outcomeUnknown ? await _confirmLeaveUnknown() : await _confirmDiscard();
        if (leave && mounted) navigator.pop();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Wydaj rozkaz szczególny')),
        body: !allowed ? const SpecialOrdersNoAccess() : _form(issuer),
      ),
    );
  }

  Widget _form(AppUser issuer) {
    final problems = _showErrors ? _draft.validate() : const SpecialOrderDraftProblems();
    final formSections = <Widget>[
      if (_day.fromCache) ...[
        const _Notice(
          key: ValueKey('issue-offline'),
          icon: Icons.cloud_off,
          color: Colors.orange,
          lines: [kSpecialOrdersOfflineNotice],
        ),
        const SizedBox(height: 16),
      ],
      if (widget.copyFrom != null) _copyNotice(),
      _section('Rodzaj rozkazu', _kindChoice()),
      _section('Nagłówek', _header(problems)),
      _section('Dla pociągu / adresat', _recipient(problems)),
      _section('Treść rozkazu', _content(problems)),
      _section('Przekazał (opcjonalnie)', _relayed(problems)),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        // Szeroki ekran (stanowisko dyspozytora): podgląd stale obok
        // formularza. Wąski: podgląd pod treścią, przed przyciskiem — żeby
        // nie dało się wydać rozkazu, nie przewinąwszy przez jego treść.
        final wide = constraints.maxWidth >= 1000;
        final preview = _section('Podgląd — to zobaczy maszynista', _preview(issuer));
        final submit = _submitArea(issuer, problems);
        if (!wide) {
          return SingleChildScrollView(
            controller: _scrollController,
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [...formSections, preview, submit],
            ),
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: SingleChildScrollView(
                controller: _scrollController,
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [...formSections, submit],
                ),
              ),
            ),
            SizedBox(
              width: 460,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  // Wynik nieudanego wydania także nad podglądem: na
                  // szerokim ekranie wzrok jest tutaj, a przycisk z błędem
                  // mógł zostać daleko w dole formularza.
                  children: [..._outcomeNotices(issuer, keySuffix: '-preview'), preview],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _section(String title, Widget child) => Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            child,
          ],
        ),
      );

  Widget _copyNotice() {
    final source = widget.copyFrom!;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: _Notice(
        icon: Icons.copy_all,
        color: scheme.primary,
        lines: [
          'Treść przeniesiona z rozkazu ${specialOrderLabel(source)}. Wybierz pociąg i sprawdź numer.',
          if (_draft.templateChangedSinceSource)
            'Wzór rozkazu zmienił się od tamtego wydania — przeczytaj treść w podglądzie.',
          for (final text in _draft.notCopied) 'Nie przeniesiono punktu, którego nie ma już we wzorze: „$text".',
        ],
      ),
    );
  }

  Widget _kindChoice() => _ChoiceRow<SpecialOrderKind>(
        values: SpecialOrderKind.values,
        selected: _draft.kind,
        enabled: !_locked,
        keyFor: (k) => ValueKey('order-kind-${k.code}'),
        titleFor: (k) => k.code,
        subtitleFor: (k) => k.label,
        onSelected: _setKind,
        big: true,
      );

  Widget _header(SpecialOrderDraftProblems problems) {
    final scheme = Theme.of(context).colorScheme;
    final place = _draft.place;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Oznaczenie miejsca', style: TextStyle(fontSize: 16)),
        const SizedBox(height: 6),
        _ChoiceRow<SpecialOrderPlace>(
          values: SpecialOrderPlace.values,
          selected: place,
          enabled: !_locked,
          keyFor: (p) => ValueKey('order-place-${p.code}'),
          titleFor: (p) => p.code,
          onSelected: _setPlace,
        ),
        if (place == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.touch_app_outlined, color: problems.place != null ? scheme.error : null),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    problems.place ?? 'Wybierz M1, M2 albo STP — od tego zależą numeracja i lista pociągów.',
                    key: const ValueKey('order-place-hint'),
                    style: TextStyle(fontSize: 16, color: problems.place != null ? scheme.error : null),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        TextFormField(
          key: const ValueKey('order-station'),
          initialValue: _draft.station,
          enabled: !_locked,
          textCapitalization: TextCapitalization.characters,
          inputFormatters: const [UpperCaseTextFormatter()],
          style: const TextStyle(fontSize: 18),
          decoration: const InputDecoration(
            labelText: 'Stacja (opcjonalnie)',
            helperText: 'Wypełnij, jeśli rozkaz wydaje dyżurny stacji; pusta, gdy dyspozytor.',
            helperMaxLines: 2,
            border: OutlineInputBorder(),
          ),
          onChanged: (v) => setState(() => _draft.station = v),
        ),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('order-number'),
          controller: _numberController,
          enabled: !_locked,
          style: const TextStyle(fontSize: 18),
          decoration: InputDecoration(
            labelText: 'Numer rozkazu',
            border: const OutlineInputBorder(),
            errorText: problems.number,
            helperMaxLines: 4,
            helperText: _numberHelper(),
          ),
          onChanged: (v) => setState(() {
            _numberTouched = true;
            _draft.number = v;
          }),
        ),
        if (_day.error != null || (_day.slow && _day.orders == null))
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton.icon(
                key: const ValueKey('day-orders-retry'),
                style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: () => setState(() {
                  _day.retry();
                  _applyNumberSuggestion();
                }),
                icon: const Icon(Icons.refresh),
                label: const Text('Ponów wczytanie dzisiejszych rozkazów', style: TextStyle(fontSize: 16)),
              ),
            ),
          ),
        if (_numberAlreadyUsed)
          // Ostrzeżenie, nie blokada: numerację prowadzi wydający (książka
          // rozkazów) i to on wie, czy powtórka jest zamierzona.
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, color: scheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Numer ${_draft.number.trim()} jest już dziś użyty dla rozkazu '
                    '${_draft.kind.code} (${place!.code}).',
                    style: const TextStyle(fontSize: 16),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        // Data rozkazu to zawsze dzień wydania — pokazana, nie do zmiany;
        // odświeżana zegarem, bo formularz bywa otwarty przez północ.
        InputDecorator(
          decoration: const InputDecoration(
            labelText: 'Dnia',
            border: OutlineInputBorder(),
            helperText: 'Data wydania — ustawiana automatycznie.',
          ),
          child: Text(formatOrderDate(_now()), key: const ValueKey('order-date'), style: const TextStyle(fontSize: 18)),
        ),
      ],
    );
  }

  String _numberHelper() {
    final place = _draft.place;
    if (place == null) return 'Najpierw wybierz oznaczenie miejsca — numeracja jest osobna dla M1, M2 i STP.';
    if (_outcomeUnknown || _confirmedIssued != null) return 'Numer zablokowany do czasu sprawdzenia wyniku wydania.';
    final suggestion = _suggestedNumber;
    if (_numberTouched) {
      // Nie nazywamy „podpowiedzią" numeru, który wpisał człowiek.
      final next = suggestion != null && suggestion != _draft.number.trim()
          ? ' Kolejny wolny wg dzisiejszej listy ${_draft.kind.code} (${place.code}): $suggestion.'
          : '';
      return 'Numer wpisany ręcznie.$next';
    }
    if (_day.date != _todayKey) {
      // Minęła północ, a nasłuch nowej doby jeszcze nie ruszył: numer w polu
      // nie jest podpowiedzią dla dnia, którego datę dostanie rozkaz.
      return 'Minęła północ — wczytuję rozkazy nowej doby, żeby podpowiedzieć numer…';
    }
    if (_day.error != null) {
      return 'Nie udało się wczytać dzisiejszych rozkazów — brak podpowiedzi, wpisz numer z książki rozkazów.';
    }
    if (_day.fromCache) {
      return 'Brak połączenia z serwerem — brak podpowiedzi (lista w pamięci urządzenia może być niepełna). '
          'Wpisz numer z książki rozkazów.';
    }
    if (_day.orders == null) {
      return _day.slow
          ? 'Serwer nie odpowiada — brak podpowiedzi, wpisz numer z książki rozkazów.'
          : 'Wczytuję dzisiejsze rozkazy, żeby podpowiedzieć numer…';
    }
    if (suggestion == null) return 'Brak podpowiedzi — wpisz numer z książki rozkazów.';
    return 'Podpowiedź: kolejny numer wśród dzisiejszych rozkazów ${_draft.kind.code} (${place.code}). '
        'Można zmienić.';
  }

  Widget _recipient(SpecialOrderDraftProblems problems) {
    final scheme = Theme.of(context).colorScheme;
    final place = _draft.place;
    if (place == null) {
      // Lista pociągów zależy od miejsca — bez niego nie pokazujemy żadnej,
      // żeby wydający nie wskazał maszynisty z nie tej linii.
      return Text(
        'Najpierw wybierz oznaczenie miejsca (M1, M2 albo STP) — od niego zależy lista pociągów.',
        key: const ValueKey('recipient-needs-place'),
        style: TextStyle(fontSize: 16, color: problems.recipient != null ? scheme.error : null),
      );
    }
    final placeLabel = switch (place) {
      SpecialOrderPlace.m1 => 'linii M1',
      SpecialOrderPlace.m2 => 'linii M2',
      SpecialOrderPlace.stp => 'żadnej linii',
    };
    final candidate = _selectedCandidate;
    final trainHelper = candidate == null
        ? 'Podpowiadane z wybranej służby.'
        : candidate.trainFromRoster
            ? 'Bieżący numer z płachty dnia — popraw, jeśli się zmienił.'
            : 'Numer $kShiftTrainFromStartNote z maszynistą.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ActiveShiftPicker(
          candidates: _candidates,
          error: _shiftsError,
          selected: candidate,
          loading: _shiftsLoading,
          loadedAt: _shiftsLoadedAt,
          onPick: _pickShift,
          onClear: () => setState(_clearRecipient),
          onReload: _loadShifts,
          now: _now(),
          placeLabel: placeLabel,
          enabled: !_locked,
        ),
        if (problems.recipient != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(problems.recipient!, style: TextStyle(fontSize: 16, color: scheme.error)),
          ),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('order-train'),
          controller: _trainController,
          enabled: !_locked,
          style: const TextStyle(fontSize: 18),
          decoration: InputDecoration(
            labelText: 'Dla pociągu (obieg/pociąg)',
            helperText: trainHelper,
            helperMaxLines: 2,
            border: const OutlineInputBorder(),
            errorText: problems.trainLabel,
          ),
          onChanged: (v) => setState(() {
            _trainTouched = true;
            _draft.trainLabel = v;
          }),
        ),
      ],
    );
  }

  Widget _content(SpecialOrderDraftProblems problems) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (problems.content != null)
          Text(problems.content!, style: TextStyle(fontSize: 16, color: scheme.error)),
        OrderClauseEditor(
          // Inny rodzaj = inny wzór; klucz pilnuje, żeby pola jednego wzoru
          // nie odziedziczyły stanu pól drugiego.
          key: ValueKey('clauses-${_draft.kind.code}'),
          draft: _draft,
          showErrors: _showErrors,
          enabled: !_locked,
          onChanged: () => setState(() {}),
        ),
      ],
    );
  }

  Widget _relayed(SpecialOrderDraftProblems problems) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Wypełnij, gdy rozkaz przekazuje maszyniście inna osoba niż wydający.',
            style: TextStyle(fontSize: 16),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              SizedBox(
                width: 320,
                child: TextFormField(
                  key: const ValueKey('order-relayed-name'),
                  initialValue: _draft.relayedByName,
                  enabled: !_locked,
                  textCapitalization: TextCapitalization.words,
                  style: const TextStyle(fontSize: 18),
                  decoration: const InputDecoration(labelText: 'Nazwisko', border: OutlineInputBorder()),
                  onChanged: (v) => setState(() => _draft.relayedByName = v),
                ),
              ),
              SizedBox(
                width: 160,
                child: TextFormField(
                  key: const ValueKey('order-relayed-time'),
                  initialValue: _draft.relayedTime,
                  enabled: !_locked,
                  keyboardType: TextInputType.datetime,
                  style: const TextStyle(fontSize: 18),
                  decoration: InputDecoration(
                    labelText: 'Godzina',
                    hintText: 'GG:MM',
                    border: const OutlineInputBorder(),
                    errorText: problems.relayed,
                    errorMaxLines: 3,
                  ),
                  onChanged: (v) => setState(() => _draft.relayedTime = v),
                ),
              ),
            ],
          ),
        ],
      );

  Widget _preview(AppUser issuer) {
    final order = _draft.preview(issuedByName: specialOrderIssuerName(issuer), now: _now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (order == null)
          const Text(
            'Podgląd pojawi się po wybraniu oznaczenia miejsca (M1, M2 albo STP).',
            key: ValueKey('order-preview-missing'),
            style: TextStyle(fontSize: 16),
          )
        else
          // draft: znacznik „Podgląd — niewydany" zamiast stanu — rozkaz,
          // którego maszynista jeszcze nie ma, nie może wyglądać na wydany.
          SpecialOrderDocument(order, key: const ValueKey('order-preview'), draft: true),
        if (!_draft.hasContent)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Nie zaznaczono jeszcze żadnego punktu.', style: TextStyle(fontSize: 16)),
          ),
      ],
    );
  }

  /// Wynik ostatniej próby wydania: pewny błąd, wynik nieznany albo „rozkaz
  /// jednak wydany". [keySuffix] odróżnia kopię nad podglądem (szeroki ekran).
  List<Widget> _outcomeNotices(AppUser issuer, {String keySuffix = ''}) {
    final scheme = Theme.of(context).colorScheme;
    final confirmed = _confirmedIssued;
    if (confirmed != null) {
      return [
        _Notice(
          key: ValueKey('issue-confirmed$keySuffix'),
          icon: Icons.check_circle,
          color: Colors.green,
          title: 'Rozkaz jednak został wydany',
          lines: [
            'Serwer ma rozkaz ${specialOrderLabel(confirmed)} — zapis doszedł, choć aplikacja nie dostała potwierdzenia. '
                'Nie wydawaj go ponownie.',
          ],
          actionLabel: 'Pokaż wydany rozkaz',
          actionIcon: Icons.open_in_new,
          onAction: () => _openIssued(confirmed, issuer),
        ),
        const SizedBox(height: 12),
      ];
    }
    final error = _issueError;
    if (error == null) return const [];
    if (_outcomeUnknown) {
      return [
        _Notice(
          key: ValueKey('issue-unknown$keySuffix'),
          icon: Icons.help_outline,
          color: scheme.error,
          title: 'Nie wiadomo, czy rozkaz został wydany',
          lines: [
            error,
            'Treść, adresat i numer są zablokowane, dopóki nie sprawdzisz wyniku. Ponowienie nie wyda drugiego '
                'egzemplarza.',
          ],
          actionLabel: 'Sprawdź i ponów',
          onAction: _busy ? null : () => _checkAndRetry(issuer),
        ),
        const SizedBox(height: 12),
      ];
    }
    return [
      _Notice(
        key: ValueKey('issue-error$keySuffix'),
        icon: Icons.cloud_off,
        color: scheme.error,
        lines: [error],
        actionLabel: 'Ponów',
        onAction: _busy ? null : () => _submit(issuer),
      ),
      const SizedBox(height: 12),
    ];
  }

  Widget _submitArea(AppUser issuer, SpecialOrderDraftProblems problems) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!problems.isEmpty) ...[
          _Notice(
            key: _problemsKey,
            icon: Icons.error_outline,
            color: scheme.error,
            title: 'Rozkazu nie można jeszcze wydać:',
            lines: problems.summary,
          ),
          const SizedBox(height: 12),
        ],
        ..._outcomeNotices(issuer),
        FilledButton.icon(
          key: const ValueKey('issue-submit'),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 64)),
          onPressed: _locked ? null : () => _submit(issuer),
          icon: _busy
              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3))
              : const Icon(Icons.send),
          label: Text(_busy ? _busyLabel : 'Wydaj rozkaz', style: const TextStyle(fontSize: 20)),
        ),
        const SizedBox(height: 24),
      ],
    );
  }
}

/// Podsumowanie przed wydaniem. Po „Wydaj rozkaz" treści nie da się już
/// zmienić (reguły bazy), więc to ostatnie miejsce na wyłapanie pomyłki w
/// rodzaju, miejscu, numerze, pociągu albo adresacie.
class _ConfirmIssueDialog extends StatelessWidget {
  final SpecialOrderDraft draft;
  final OrderRecipientCandidate? candidate;
  final bool numberAlreadyUsed;
  final DateTime date;

  const _ConfirmIssueDialog({
    required this.draft,
    required this.candidate,
    required this.numberAlreadyUsed,
    required this.date,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final station = normalizeOrderFieldValue(OrderFieldType.station, draft.station);
    final place = draft.place!.code;
    final train = draft.trainLabel.trim();
    final candidate = this.candidate;
    Widget line(String label, String value) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '$label: '),
                TextSpan(text: value, style: const TextStyle(fontWeight: FontWeight.bold)),
              ],
            ),
            style: const TextStyle(fontSize: 18),
          ),
        );
    Widget warning(String text, {Key? key}) => Padding(
          key: key,
          padding: const EdgeInsets.only(top: 6, bottom: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(child: Text(text, style: TextStyle(fontSize: 16, color: scheme.error))),
            ],
          ),
        );
    final trainNote = candidate == null
        ? null
        : train != candidate.trainLabel
            ? 'Pociąg wpisany ręcznie — na liście służb: ${candidate.trainLabel.isEmpty ? 'bez numeru' : candidate.trainLabel}.'
            : !candidate.trainFromRoster
                ? 'Numer pociągu $kShiftTrainFromStartNote z maszynistą.'
                : null;
    return AlertDialog(
      title: const Text('Wydać rozkaz?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            line('Rodzaj', draft.kind.label),
            line('Numer', draft.number.trim()),
            line('Miejsce', station.isEmpty ? place : '$place, stacja $station'),
            line('Dnia', formatOrderDate(date)),
            line('Pociąg', train),
            if (trainNote != null) warning(trainNote, key: const ValueKey('confirm-train-note')),
            line('Adresat', draft.recipientName.trim()),
            if (candidate != null && candidate.hasDuplicateLabel)
              warning(
                'Tę samą etykietę ${candidate.trainLabel} ma też: ${candidate.sameLabelDrivers.join(', ')}. '
                'Sprawdź, czy adresatem ma być ${draft.recipientName.trim()}.',
                key: const ValueKey('confirm-duplicate-label'),
              ),
            line('Punktów', '${draft.selectedClauses.length}'),
            if (numberAlreadyUsed)
              warning('Numer ${draft.number.trim()} jest już dziś użyty dla rozkazu ${draft.kind.code} ($place).'),
            const SizedBox(height: 8),
            const Text(
              'Po wydaniu treści nie można zmienić — pomyłkę poprawia się odwołaniem i wydaniem nowego rozkazu.',
              style: TextStyle(fontSize: 16),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Wróć do formularza', style: TextStyle(fontSize: 16)),
        ),
        FilledButton(
          key: const ValueKey('issue-confirm'),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Wydaj rozkaz', style: TextStyle(fontSize: 16)),
        ),
      ],
    );
  }
}

class _ExitDialog extends StatelessWidget {
  final String title;
  final String text;
  final String leaveLabel;

  const _ExitDialog({required this.title, required this.text, required this.leaveLabel});

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(title),
        content: Text(text, style: const TextStyle(fontSize: 16)),
        actions: [
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Zostań', style: TextStyle(fontSize: 16)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(leaveLabel, style: const TextStyle(fontSize: 16)),
          ),
        ],
      );
}

/// Wybór jednej z kilku opcji dużymi polami. Zaznaczenie widać po ptaszku i
/// grubej ramce (nie po samym kolorze), a pole ma co najmniej 56 px.
/// [selected] `null` = nic jeszcze nie wybrano (żadne pole nie ma ptaszka).
class _ChoiceRow<T> extends StatelessWidget {
  final List<T> values;
  final T? selected;
  final bool enabled;
  final Key Function(T) keyFor;
  final String Function(T) titleFor;
  final String Function(T)? subtitleFor;
  final ValueChanged<T> onSelected;
  final bool big;

  const _ChoiceRow({
    required this.values,
    required this.selected,
    required this.enabled,
    required this.keyFor,
    required this.titleFor,
    required this.onSelected,
    this.subtitleFor,
    this.big = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        for (final (index, value) in values.indexed) ...[
          if (index > 0) const SizedBox(width: 12),
          Expanded(
            child: Semantics(
              button: true,
              selected: value == selected,
              child: Material(
                color: value == selected ? scheme.primaryContainer : scheme.surfaceContainerHighest,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: value == selected ? scheme.primary : scheme.outlineVariant,
                    width: value == selected ? 3 : 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: keyFor(value),
                  onTap: enabled ? () => onSelected(value) : null,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: big ? 88 : 56),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            value == selected ? Icons.check_circle : Icons.radio_button_unchecked,
                            color: value == selected ? scheme.primary : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  titleFor(value),
                                  style: TextStyle(fontSize: big ? 32 : 20, fontWeight: FontWeight.bold),
                                ),
                                if (subtitleFor != null)
                                  Text(subtitleFor!(value), style: const TextStyle(fontSize: 16)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String? title;
  final List<String> lines;
  final String? actionLabel;
  final IconData actionIcon;
  final VoidCallback? onAction;

  const _Notice({
    super.key,
    required this.icon,
    required this.color,
    required this.lines,
    this.title,
    this.actionLabel,
    this.actionIcon = Icons.refresh,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      // Wynik wydania (np. „nie wiadomo, czy wydany") ma być odczytany przez
      // czytnik ekranu bez przenoszenia fokusu.
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          border: Border.all(color: color, width: 2),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (title != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(title!, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                    ),
                  for (final line in lines)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        lines.length > 1 || title != null ? '• $line' : line,
                        style: const TextStyle(fontSize: 16),
                      ),
                    ),
                  if (actionLabel != null) ...[
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                      onPressed: onAction,
                      icon: Icon(actionIcon),
                      label: Text(actionLabel!, style: const TextStyle(fontSize: 16)),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
