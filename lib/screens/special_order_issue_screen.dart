import 'dart:async';

import 'package:flutter/material.dart';

import '../data/repositories/shift_repository.dart';
import '../models/capability.dart';
import '../models/shift.dart';
import '../models/special_order.dart';
import '../models/special_order_template.dart';
import '../services/auth_service.dart';
import '../services/special_order_sync_service.dart';
import '../widgets/special_order_document.dart';
import '../widgets/special_order_form/active_shift_picker.dart';
import '../widgets/special_order_form/order_clause_editor.dart';
import '../widgets/special_order_form/order_field_input.dart';
import '../widgets/special_order_form/special_order_draft.dart';
import 'special_orders_board_screen.dart';

/// Ile czekamy na listę aktywnych służb. Odczyt bez sieci potrafi milczeć —
/// po tym czasie mówimy, że listy nie ma, i dajemy ponowić.
const _shiftsTimeout = Duration(seconds: 12);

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

  const SpecialOrderIssueScreen({
    super.key,
    this.service,
    this.shiftRepository,
    this.issuer,
    this.now,
    this.copyFrom,
  });

  @override
  State<SpecialOrderIssueScreen> createState() => _SpecialOrderIssueScreenState();
}

class _SpecialOrderIssueScreenState extends State<SpecialOrderIssueScreen> {
  late final SpecialOrderSyncService _service = widget.service ?? SpecialOrderSyncService();
  late final ShiftRepository _shiftRepository = widget.shiftRepository ?? ShiftRepository();
  late final SpecialOrderDraft _draft;

  final _numberController = TextEditingController();
  final _trainController = TextEditingController();
  final _scrollController = ScrollController();
  final _problemsKey = GlobalKey();

  /// Wydający sam wpisał numer — podpowiedź już go nie nadpisuje.
  bool _numberTouched = false;

  List<Shift>? _shifts;
  String? _shiftsError;
  Shift? _selectedShift;
  int _shiftsRequest = 0;

  /// Dzisiejsze rozkazy: podpowiedź numeru i ochrona przed wydaniem tego
  /// samego rozkazu drugi raz. `null` = jeszcze nie wiadomo.
  List<SpecialOrder>? _todayOrders;
  bool _todayOrdersFailed = false;
  StreamSubscription<List<SpecialOrder>>? _ordersSub;

  bool _showErrors = false;
  bool _busy = false;
  String? _issueError;

  /// Identyczny rozkaz znaleziony na dzisiejszej liście (patrz [_issue]).
  SpecialOrder? _alreadyIssued;

  DateTime _now() => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    final source = widget.copyFrom;
    _draft = source != null ? SpecialOrderDraft.copyOf(source) : SpecialOrderDraft();
    _watchTodayOrders();
    _loadShifts();
  }

  @override
  void dispose() {
    _ordersSub?.cancel();
    _numberController.dispose();
    _trainController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _watchTodayOrders() {
    _ordersSub?.cancel();
    _todayOrdersFailed = false;
    _ordersSub = _service.watchIssuedOn(SpecialOrder.dateKey(_now())).listen(
      (orders) {
        if (!mounted) return;
        setState(() {
          _todayOrders = orders;
          _todayOrdersFailed = false;
          _applyNumberSuggestion();
        });
      },
      onError: (Object _) {
        if (!mounted) return;
        // Bez listy nie zgadujemy numeru: „1" podpowiedziane na ślepo
        // wyglądałoby jak prawdziwa podpowiedź.
        setState(() {
          _todayOrders = null;
          _todayOrdersFailed = true;
        });
      },
    );
  }

  /// Podpowiada kolejny numer, dopóki wydający nie wpisał własnego. To tylko
  /// podpowiedź — numer prowadzi wydający (książka rozkazów).
  void _applyNumberSuggestion() {
    final orders = _todayOrders;
    if (_numberTouched || orders == null) return;
    final suggestion = suggestNextOrderNumber(orders, kind: _draft.kind, place: _draft.place);
    if (_numberController.text != suggestion) _numberController.text = suggestion;
    _draft.number = suggestion;
  }

  Future<void> _loadShifts() async {
    final request = ++_shiftsRequest;
    // Pierwsze wywołanie idzie z initState — tam stan ustawia się wprost,
    // bez setState.
    if (_shifts != null || _shiftsError != null) {
      setState(() {
        _shifts = null;
        _shiftsError = null;
      });
    }
    try {
      final shifts = await _shiftRepository.getAllActiveShifts().timeout(_shiftsTimeout);
      if (!mounted || request != _shiftsRequest) return;
      setState(() {
        _shifts = shifts;
        _keepSelectionIfStillValid();
      });
    } catch (_) {
      if (!mounted || request != _shiftsRequest) return;
      setState(() {
        _shiftsError = 'Nie udało się wczytać aktywnych służb (brak sieci albo uprawnień). '
            'Bez tej listy nie można wskazać adresata, więc rozkazu nie da się wydać.';
        _clearRecipient();
      });
    }
  }

  List<Shift> get _shiftsForPlace => shiftsForOrderPlace(_shifts ?? const [], _draft.place);

  /// Adresat zostaje tylko wtedy, gdy jego służba nadal jest na liście dla
  /// wybranego miejsca — po zmianie linii albo odświeżeniu nie może wisieć
  /// maszynista, którego już tam nie ma.
  void _keepSelectionIfStillValid() {
    final selected = _selectedShift;
    if (selected == null) return;
    final still = _shiftsForPlace.where((s) => s.id == selected.id && s.uid == selected.uid);
    if (still.isEmpty) {
      _clearRecipient();
    } else {
      _selectedShift = still.first;
    }
  }

  void _clearRecipient() {
    _selectedShift = null;
    _draft.clearRecipient();
  }

  void _pickShift(Shift shift) {
    setState(() {
      _selectedShift = shift;
      _draft.setRecipient(shift);
      // Pociąg podpowiadamy ze służby (obieg/pociąg jak na płachcie); pole
      // zostaje edytowalne, bo numer pociągu mógł się zmienić w trakcie dnia.
      final label = shiftTrainLabel(shift);
      _trainController.text = label;
      _draft.trainLabel = label;
      _alreadyIssued = null;
    });
  }

  void _setKind(SpecialOrderKind kind) {
    if (kind == _draft.kind) return;
    setState(() {
      _draft.kind = kind;
      _applyNumberSuggestion();
    });
  }

  void _setPlace(SpecialOrderPlace place) {
    if (place == _draft.place) return;
    setState(() {
      _draft.place = place;
      _keepSelectionIfStillValid();
      _applyNumberSuggestion();
    });
  }

  /// Numer wpisany w formularzu jest już dziś zajęty przez rozkaz tego
  /// samego rodzaju i miejsca — ostrzeżenie, nie blokada (numerację prowadzi
  /// wydający).
  bool get _numberAlreadyUsed {
    final number = _draft.number.trim();
    if (number.isEmpty) return false;
    return (_todayOrders ?? const <SpecialOrder>[])
        .any((o) => o.kind == _draft.kind && o.place == _draft.place && o.number.trim() == number);
  }

  /// Ten sam rozkaz (wydający, rodzaj, miejsce, numer, adresat, treść) jest
  /// już na dzisiejszej liście i nie jest odwołany. Zdarza się po zapisie,
  /// który przekroczył limit czasu, a jednak doszedł — wtedy „Ponów" nie może
  /// wydać drugiego egzemplarza.
  SpecialOrder? _findAlreadyIssued(SpecialOrder order) {
    String text(SpecialOrder o) => o.clauses.map((c) => c.text).join('\n');
    for (final o in _todayOrders ?? const <SpecialOrder>[]) {
      if (o.status != SpecialOrderStatus.revoked &&
          o.issuedByUid == order.issuedByUid &&
          o.kind == order.kind &&
          o.place == order.place &&
          o.number == order.number &&
          o.recipientUid == order.recipientUid &&
          text(o) == text(order)) {
        return o;
      }
    }
    return null;
  }

  Future<void> _submit(AppUser issuer) async {
    if (_busy) return;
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
    // Od tej chwili numer jest tym, który wydający zobaczy w podsumowaniu i
    // zatwierdzi — podpowiedź nie może go już podmienić (np. gdy w trakcie
    // potwierdzania inny dyspozytor wyda swój rozkaz albo gdy na liście
    // pojawi się nasz własny zapis po przekroczonym limicie czasu).
    _numberTouched = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _ConfirmIssueDialog(draft: _draft, numberAlreadyUsed: _numberAlreadyUsed),
    );
    if (confirmed != true || !mounted) return;
    await _issue(issuer);
  }

  Future<void> _issue(AppUser issuer) async {
    final selectedShift = _selectedShift;
    if (selectedShift == null) return;
    // Godzina wydania i data z zegara w chwili wydania, nie otwarcia ekranu.
    final order = _draft.build(
      issuedByUid: issuer.uid,
      issuedByName: specialOrderIssuerName(issuer),
      now: _now(),
    );
    final existing = _findAlreadyIssued(order);
    if (existing != null) {
      setState(() {
        _alreadyIssued = existing;
        _issueError = null;
      });
      return;
    }

    setState(() {
      _busy = true;
      _issueError = null;
      _alreadyIssued = null;
    });

    // Lista służb mogła się zestarzeć, gdy wydający wypełniał formularz:
    // maszynista, który skończył służbę, rozkazu już nie zobaczy. Sprawdzamy
    // tuż przed zapisem, a gdy się nie da sprawdzić — nie wydajemy na ślepo.
    final List<Shift> active;
    try {
      active = await _shiftRepository.getAllActiveShifts().timeout(_shiftsTimeout);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _issueError = 'Rozkaz NIE został wydany: nie udało się sprawdzić, czy służba adresata nadal trwa '
            '(brak sieci?).';
      });
      return;
    }
    if (!mounted) return;
    if (!active.any((s) => s.id == selectedShift.id && s.uid == selectedShift.uid)) {
      setState(() {
        _busy = false;
        _shifts = active;
        _clearRecipient();
        _showErrors = true;
        _issueError = 'Rozkaz NIE został wydany: ${selectedShift.driverName} zakończył służbę. '
            'Wybierz pociąg ponownie.';
      });
      return;
    }

    try {
      final id = await _service.issue(order);
      if (!mounted) return;
      final issued = SpecialOrder.fromFirestore(id, order.toFirestore());
      // Zamiast formularza — szczegóły wydanego rozkazu („Czeka na
      // potwierdzenie"), na żywo.
      Navigator.of(context).pushReplacement(_detailRoute(issued, issuer));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _issueError = 'Rozkaz NIE został wydany. ${describeSpecialOrderError(e)}';
      });
    }
  }

  Route<void> _detailRoute(SpecialOrder order, AppUser issuer) => specialOrderDetailRoute(
        order: order,
        service: _service,
        shiftRepository: widget.shiftRepository,
        issuer: issuer,
        now: widget.now,
      );

  Future<bool> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Porzucić niewydany rozkaz?'),
        content: const Text(
          'Zaznaczone punkty i wpisane pola przepadną. Rozkaz nie został wydany.',
          style: TextStyle(fontSize: 16),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Zostań', style: TextStyle(fontSize: 16)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Porzuć', style: TextStyle(fontSize: 16)),
          ),
        ],
      ),
    );
    return discard == true;
  }

  @override
  Widget build(BuildContext context) {
    final issuer = resolveSpecialOrderIssuer(context, widget.issuer);
    final allowed = issuer != null && issuer.can(Capability.issueSpecialOrders);
    return PopScope(
      // Przypadkowe „wstecz" w połowie dyktowania nie może skasować treści,
      // a w trakcie zapisu nie wolno wyjść, nie znając jego wyniku.
      canPop: !_busy && !_draft.hasContent,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _busy) return;
        final navigator = Navigator.of(context);
        if (await _confirmDiscard() && mounted) navigator.pop();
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
      if (widget.copyFrom != null) _copyNotice(),
      _section('Rodzaj rozkazu', _kindChoice()),
      _section('Nagłówek', _header(problems)),
      _section('Dla pociągu / adresat', _recipient(problems)),
      _section('Treść rozkazu', _content(problems)),
      _section('Przekazał (opcjonalnie)', _relayed(problems)),
    ];
    final preview = _section('Podgląd — to zobaczy maszynista', _preview(issuer));
    final submit = _submitArea(issuer, problems);

    return LayoutBuilder(
      builder: (context, constraints) {
        // Szeroki ekran (stanowisko dyspozytora): podgląd stale obok
        // formularza. Wąski: podgląd pod treścią, przed przyciskiem — żeby
        // nie dało się wydać rozkazu, nie przewinąwszy przez jego treść.
        final wide = constraints.maxWidth >= 1000;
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
              child: SingleChildScrollView(padding: const EdgeInsets.all(12), child: preview),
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
          'Treść przeniesiona z rozkazu ${source.kind.code} nr ${source.number} (pociąg ${source.trainLabel}). '
              'Wybierz pociąg i sprawdź numer.',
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
        enabled: !_busy,
        keyFor: (k) => ValueKey('order-kind-${k.code}'),
        titleFor: (k) => k.code,
        subtitleFor: (k) => k.label,
        onSelected: _setKind,
        big: true,
      );

  Widget _header(SpecialOrderDraftProblems problems) {
    final today = _now();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Oznaczenie miejsca', style: TextStyle(fontSize: 16)),
        const SizedBox(height: 6),
        _ChoiceRow<SpecialOrderPlace>(
          values: SpecialOrderPlace.values,
          selected: _draft.place,
          enabled: !_busy,
          keyFor: (p) => ValueKey('order-place-${p.code}'),
          titleFor: (p) => p.code,
          onSelected: _setPlace,
        ),
        const SizedBox(height: 16),
        TextFormField(
          key: const ValueKey('order-station'),
          initialValue: _draft.station,
          enabled: !_busy,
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
          enabled: !_busy,
          style: const TextStyle(fontSize: 18),
          decoration: InputDecoration(
            labelText: 'Numer rozkazu',
            border: const OutlineInputBorder(),
            errorText: problems.number,
            helperMaxLines: 3,
            helperText: _numberHelper(),
          ),
          onChanged: (v) => setState(() {
            _numberTouched = true;
            _draft.number = v;
            _alreadyIssued = null;
          }),
        ),
        if (_numberAlreadyUsed)
          // Ostrzeżenie, nie blokada: numerację prowadzi wydający (książka
          // rozkazów) i to on wie, czy powtórka jest zamierzona.
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, color: Theme.of(context).colorScheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Numer ${_draft.number.trim()} jest już dziś użyty dla rozkazu '
                    '${_draft.kind.code} (${_draft.place.code}).',
                    style: const TextStyle(fontSize: 16),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        // Data rozkazu to zawsze dzień wydania — pokazana, nie do zmiany.
        InputDecorator(
          decoration: const InputDecoration(
            labelText: 'Dnia',
            border: OutlineInputBorder(),
            helperText: 'Data wydania — ustawiana automatycznie.',
          ),
          child: Text(formatOrderDate(today), key: const ValueKey('order-date'), style: const TextStyle(fontSize: 18)),
        ),
      ],
    );
  }

  String _numberHelper() {
    if (_todayOrdersFailed) {
      return 'Nie udało się wczytać dzisiejszych rozkazów — brak podpowiedzi, wpisz numer z książki rozkazów.';
    }
    if (_todayOrders == null) return 'Wczytuję dzisiejsze rozkazy, żeby podpowiedzieć numer…';
    return 'Podpowiedź: kolejny numer wśród dzisiejszych rozkazów ${_draft.kind.code} (${_draft.place.code}). '
        'Można zmienić.';
  }

  Widget _recipient(SpecialOrderDraftProblems problems) {
    final scheme = Theme.of(context).colorScheme;
    final placeLabel = switch (_draft.place) {
      SpecialOrderPlace.m1 => 'linii M1',
      SpecialOrderPlace.m2 => 'linii M2',
      SpecialOrderPlace.stp => 'żadnej linii',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ActiveShiftPicker(
          shifts: _shifts == null ? null : _shiftsForPlace,
          error: _shiftsError,
          selected: _selectedShift,
          onPick: _pickShift,
          onClear: () => setState(_clearRecipient),
          onReload: _loadShifts,
          now: _now(),
          placeLabel: placeLabel,
          enabled: !_busy,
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
          enabled: !_busy,
          style: const TextStyle(fontSize: 18),
          decoration: InputDecoration(
            labelText: 'Dla pociągu (obieg/pociąg)',
            helperText: 'Podpowiadane z wybranej służby — popraw, jeśli numer pociągu się zmienił.',
            helperMaxLines: 2,
            border: const OutlineInputBorder(),
            errorText: problems.trainLabel,
          ),
          onChanged: (v) => setState(() {
            _draft.trainLabel = v;
            _alreadyIssued = null;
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
          enabled: !_busy,
          onChanged: () => setState(() => _alreadyIssued = null),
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
                  enabled: !_busy,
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
                  enabled: !_busy,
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

  Widget _preview(AppUser issuer) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SpecialOrderDocument(
            _draft.preview(issuedByName: specialOrderIssuerName(issuer), now: _now()),
            key: const ValueKey('order-preview'),
          ),
          if (!_draft.hasContent)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Nie zaznaczono jeszcze żadnego punktu.', style: TextStyle(fontSize: 16)),
            ),
        ],
      );

  Widget _submitArea(AppUser issuer, SpecialOrderDraftProblems problems) {
    final scheme = Theme.of(context).colorScheme;
    final existing = _alreadyIssued;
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
        if (_issueError != null) ...[
          _Notice(
            key: const ValueKey('issue-error'),
            icon: Icons.cloud_off,
            color: scheme.error,
            lines: [_issueError!],
            actionLabel: 'Ponów',
            onAction: _busy ? null : () => _submit(issuer),
          ),
          const SizedBox(height: 12),
        ],
        if (existing != null) ...[
          _Notice(
            key: const ValueKey('already-issued'),
            icon: Icons.info_outline,
            color: scheme.primary,
            lines: [
              'Taki sam rozkaz (${existing.kind.code} nr ${existing.number}, pociąg ${existing.trainLabel}, '
                  'ten sam adresat i treść) jest już na liście wydanych — nie wydano go drugi raz.',
            ],
            actionLabel: 'Pokaż wydany rozkaz',
            actionIcon: Icons.open_in_new,
            onAction: () => Navigator.of(context).pushReplacement(_detailRoute(existing, issuer)),
          ),
          const SizedBox(height: 12),
        ],
        FilledButton.icon(
          key: const ValueKey('issue-submit'),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 64)),
          onPressed: _busy ? null : () => _submit(issuer),
          icon: _busy
              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3))
              : const Icon(Icons.send),
          label: Text(_busy ? 'Wydaję rozkaz…' : 'Wydaj rozkaz', style: const TextStyle(fontSize: 20)),
        ),
        const SizedBox(height: 24),
      ],
    );
  }
}

/// Podsumowanie przed wydaniem. Po „Wydaj rozkaz" treści nie da się już
/// zmienić (reguły bazy), więc to ostatnie miejsce na wyłapanie pomyłki w
/// rodzaju, numerze, pociągu albo adresacie.
class _ConfirmIssueDialog extends StatelessWidget {
  final SpecialOrderDraft draft;
  final bool numberAlreadyUsed;

  const _ConfirmIssueDialog({required this.draft, required this.numberAlreadyUsed});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final station = normalizeOrderFieldValue(OrderFieldType.station, draft.station);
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
    return AlertDialog(
      title: const Text('Wydać rozkaz?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            line('Rodzaj', draft.kind.label),
            line('Numer', draft.number.trim()),
            line('Miejsce', station.isEmpty ? draft.place.code : '${draft.place.code}, stacja $station'),
            line('Pociąg', draft.trainLabel.trim()),
            line('Adresat', draft.recipientName),
            line('Punktów', '${draft.selectedClauses.length}'),
            if (numberAlreadyUsed)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded, color: scheme.error),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Numer ${draft.number.trim()} jest już dziś użyty dla rozkazu '
                        '${draft.kind.code} (${draft.place.code}).',
                        style: TextStyle(fontSize: 16, color: scheme.error),
                      ),
                    ),
                  ],
                ),
              ),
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

/// Wybór jednej z kilku opcji dużymi polami. Zaznaczenie widać po ptaszku i
/// grubej ramce (nie po samym kolorze), a pole ma co najmniej 56 px.
class _ChoiceRow<T> extends StatelessWidget {
  final List<T> values;
  final T selected;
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
    return Container(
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
                    child: Text(lines.length > 1 || title != null ? '• $line' : line, style: const TextStyle(fontSize: 16)),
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
    );
  }
}
