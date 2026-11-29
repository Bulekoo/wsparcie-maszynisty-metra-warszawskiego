import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/shift_repository.dart';
import '../models/capability.dart';
import '../models/special_order.dart';
import '../models/special_order_template.dart';
import '../providers/auth_provider.dart';
import '../services/auth_service.dart';
import '../services/special_order_sync_service.dart';
import '../widgets/special_order_document.dart';
import '../widgets/special_order_form/special_order_draft.dart';
import 'special_order_issue_screen.dart';

/// Po jakim czasie bez potwierdzenia rozkaz jest na tablicy wyróżniany.
/// Rozkaz jest dyktowany przez radio i maszynista potwierdza go od ręki —
/// trzy minuty ciszy znaczą, że coś nie doszło i trzeba wrócić do radia.
const kSpecialOrderAckOverdue = Duration(minutes: 3);

/// Ile rozkaz czeka na potwierdzenie; `null`, gdy już nie czeka.
Duration? specialOrderWaiting(SpecialOrder order, DateTime now) {
  if (!order.awaitsAcknowledgement) return null;
  final waited = now.difference(order.issuedAt);
  return waited.isNegative ? Duration.zero : waited;
}

bool isSpecialOrderOverdue(SpecialOrder order, DateTime now) {
  final waited = specialOrderWaiting(order, now);
  return waited != null && waited > kSpecialOrderAckOverdue;
}

/// „4 min", „1 godz. 12 min" — czas oczekiwania na potwierdzenie.
String formatOrderWaiting(Duration waited) {
  final minutes = waited.inMinutes;
  if (minutes < 1) return 'niecałą minutę';
  if (minutes < 60) return '$minutes min';
  return '${minutes ~/ 60} godz. ${minutes % 60} min';
}

/// Kolejność na tablicy: najpierw rozkazy czekające na potwierdzenie (te
/// wymagają uwagi wydającego), a wśród nich najdłużej czekający na samej
/// górze; pod nimi reszta, najnowsze pierwsze.
List<SpecialOrder> sortSpecialOrdersForBoard(Iterable<SpecialOrder> orders) {
  final waiting = [
    for (final o in orders)
      if (o.awaitsAcknowledgement) o,
  ]..sort((a, b) => a.issuedAt.compareTo(b.issuedAt));
  final rest = [
    for (final o in orders)
      if (!o.awaitsAcknowledgement) o,
  ]..sort((a, b) => b.issuedAt.compareTo(a.issuedAt));
  return [...waiting, ...rest];
}

/// Krótka informacja dla wydającego, że maszynista potwierdził rozkaz.
String specialOrderAcknowledgedMessage(SpecialOrder order) {
  final at = order.acknowledgedAt;
  final who = order.acknowledgedByName.isEmpty ? order.recipientName : order.acknowledgedByName;
  return 'Rozkaz ${order.kind.code} nr ${order.number} potwierdzony przez $who'
      '${at == null ? '' : ' o ${formatOrderTime(at)}'}';
}

/// Komunikat po nieudanym ODCZYCIE rozkazów (tablica, szczegóły).
String describeSpecialOrderLoadError(Object error) {
  if (error is FirebaseException && error.code == 'permission-denied') {
    return 'Brak uprawnień do podglądu rozkazów.';
  }
  return 'Nie udało się wczytać rozkazów (brak sieci?). Stan rozkazów jest nieznany.';
}

/// „Wydał" / „Odwołał" — nazwisko zalogowanego tak, jak w reszcie aplikacji.
String specialOrderIssuerName(AppUser user) => user.displayName;

/// Kto wydaje: konto podane parametrem (testy, podgląd) albo zalogowane.
AppUser? resolveSpecialOrderIssuer(BuildContext context, AppUser? injected) =>
    injected ?? context.watch<AuthProvider>().appUser;

/// Ekran dla konta bez [Capability.issueSpecialOrders] — kafelek i tak jest
/// bramkowany w nawigacji, ale ekran nie polega na tym, kto go otworzył.
class SpecialOrdersNoAccess extends StatelessWidget {
  const SpecialOrdersNoAccess({super.key});

  @override
  Widget build(BuildContext context) => const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_outline, size: 48),
              SizedBox(height: 12),
              Text(
                'To konto nie ma uprawnienia do wydawania rozkazów szczególnych.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16),
              ),
            ],
          ),
        ),
      );
}

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Tablica wydającego: rozkazy „S" i „O" z wybranego dnia, na żywo.
///
/// Wydający musi z niej wyczytać jedno: które rozkazy maszynista już
/// potwierdził, a które nadal wiszą. Dlatego nieprzyjęte są na górze, długo
/// nieprzyjęte są wyróżnione, a potwierdzenie przychodzące przy otwartej
/// tablicy jest ogłaszane osobnym komunikatem.
class SpecialOrdersBoardScreen extends StatefulWidget {
  final SpecialOrderSyncService? service;
  final ShiftRepository? shiftRepository;

  /// Zalogowany wydający; domyślnie konto z [AuthProvider].
  final AppUser? issuer;
  final DateTime Function()? now;

  /// Dzień pokazywany po otwarciu; domyślnie dziś.
  final DateTime? initialDate;

  const SpecialOrdersBoardScreen({
    super.key,
    this.service,
    this.shiftRepository,
    this.issuer,
    this.now,
    this.initialDate,
  });

  @override
  State<SpecialOrdersBoardScreen> createState() => _SpecialOrdersBoardScreenState();
}

class _SpecialOrdersBoardScreenState extends State<SpecialOrdersBoardScreen> {
  late final SpecialOrderSyncService _service = widget.service ?? SpecialOrderSyncService();
  late DateTime _date = _dateOnly(widget.initialDate ?? _now());

  StreamSubscription<List<SpecialOrder>>? _sub;
  List<SpecialOrder>? _orders;
  Object? _error;

  /// Pierwszy odczyt trwa podejrzanie długo (Firestore bez sieci nie zgłasza
  /// błędu, tylko milczy) — mówimy to zamiast kręcić kółkiem bez końca.
  bool _slow = false;
  Timer? _slowTimer;

  /// Stany z poprzedniego odczytu — po nich poznajemy, że rozkaz właśnie
  /// przeszedł z „czeka" na „potwierdzony".
  Map<String, SpecialOrderStatus> _lastStatuses = {};

  /// Odświeża czasy oczekiwania („czeka 4 min") bez nowych danych z bazy.
  Timer? _ticker;

  DateTime _now() => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _subscribe();
    _ticker = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _slowTimer?.cancel();
    _ticker?.cancel();
    super.dispose();
  }

  void _subscribe() {
    _sub?.cancel();
    _slowTimer?.cancel();
    _orders = null;
    _error = null;
    _slow = false;
    // Inny dzień albo ponowienie = nowa lista; jej pierwszy odczyt niczego
    // nie „potwierdza", więc nie ma czego ogłaszać.
    _lastStatuses = {};
    _slowTimer = Timer(const Duration(seconds: 10), () {
      if (mounted && _orders == null && _error == null) setState(() => _slow = true);
    });
    _sub = _service.watchIssuedOn(SpecialOrder.dateKey(_date)).listen(
      _onOrders,
      onError: (Object e) {
        if (!mounted) return;
        // Po błędzie NIE zostawiamy starej listy: „czeka" albo „brak
        // rozkazów" z nieaktualnych danych byłoby gorsze niż jawny błąd.
        setState(() {
          _error = e;
          _orders = null;
        });
      },
    );
  }

  void _onOrders(List<SpecialOrder> orders) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    for (final order in orders) {
      if (_lastStatuses[order.id] == SpecialOrderStatus.issued && order.status == SpecialOrderStatus.acknowledged) {
        messenger?.showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 6),
            content: Row(
              children: [
                const Icon(Icons.check_circle, color: Colors.green),
                const SizedBox(width: 12),
                Expanded(child: Text(specialOrderAcknowledgedMessage(order), style: const TextStyle(fontSize: 16))),
              ],
            ),
          ),
        );
      }
    }
    _lastStatuses = {for (final o in orders) o.id: o.status};
    setState(() {
      _orders = orders;
      _error = null;
      _slow = false;
    });
  }

  void _showDate(DateTime date) {
    final day = _dateOnly(date);
    if (day == _date) return;
    setState(() {
      _date = day;
      _subscribe();
    });
  }

  Future<void> _pickDate() async {
    final today = _dateOnly(_now());
    final picked = await showDatePicker(
      context: context,
      initialDate: _date.isAfter(today) ? today : _date,
      firstDate: DateTime(2026),
      lastDate: today,
      helpText: 'Rozkazy z dnia',
    );
    if (picked != null && mounted) _showDate(picked);
  }

  void _openIssue(AppUser issuer) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SpecialOrderIssueScreen(
          service: _service,
          shiftRepository: widget.shiftRepository,
          issuer: issuer,
          now: widget.now,
        ),
      ),
    );
  }

  void _openDetail(SpecialOrder order, AppUser issuer) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SpecialOrderDetailScreen(
          orderId: order.id,
          orderDate: order.orderDate,
          initialOrder: order,
          service: _service,
          shiftRepository: widget.shiftRepository,
          issuer: issuer,
          now: widget.now,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final issuer = resolveSpecialOrderIssuer(context, widget.issuer);
    final allowed = issuer != null && issuer.can(Capability.issueSpecialOrders);
    return Scaffold(
      appBar: AppBar(title: const Text('Rozkazy szczególne — wydane')),
      floatingActionButton: allowed
          ? FloatingActionButton.extended(
              key: const ValueKey('issue-order'),
              onPressed: () => _openIssue(issuer),
              icon: const Icon(Icons.add),
              label: const Text('Wydaj rozkaz', style: TextStyle(fontSize: 16)),
            )
          : null,
      body: !allowed
          ? const SpecialOrdersNoAccess()
          : Column(
              children: [
                _dateBar(),
                const Divider(height: 1),
                Expanded(child: _content(issuer)),
              ],
            ),
    );
  }

  Widget _dateBar() {
    final today = _dateOnly(_now());
    final isToday = _date == today;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Poprzedni dzień',
            icon: const Icon(Icons.chevron_left),
            onPressed: () => _showDate(_date.subtract(const Duration(days: 1))),
          ),
          Expanded(
            child: TextButton.icon(
              key: const ValueKey('board-date'),
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: _pickDate,
              icon: const Icon(Icons.calendar_today),
              label: Text(
                isToday ? '${formatOrderDate(_date)} (dziś)' : formatOrderDate(_date),
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          if (!isToday)
            TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: () => _showDate(today),
              child: const Text('Dziś', style: TextStyle(fontSize: 16)),
            ),
          IconButton(
            tooltip: 'Następny dzień',
            icon: const Icon(Icons.chevron_right),
            // Rozkazów z jutra nie ma — data rozkazu to zawsze dzień wydania.
            onPressed: isToday || _date.isAfter(today) ? null : () => _showDate(DateTime(_date.year, _date.month, _date.day + 1)),
          ),
        ],
      ),
    );
  }

  Widget _content(AppUser issuer) {
    final error = _error;
    if (error != null) {
      return _CenteredState(
        icon: Icons.cloud_off,
        text: describeSpecialOrderLoadError(error),
        actionLabel: 'Ponów',
        onAction: () => setState(_subscribe),
        isError: true,
      );
    }
    final orders = _orders;
    if (orders == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                _slow
                    ? 'Serwer nie odpowiada (brak sieci?). Rozkazy jeszcze się nie wczytały.'
                    : 'Wczytuję rozkazy…',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 16),
              ),
              if (_slow) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                  onPressed: () => setState(_subscribe),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Ponów', style: TextStyle(fontSize: 16)),
                ),
              ],
            ],
          ),
        ),
      );
    }
    if (orders.isEmpty) {
      return _CenteredState(
        icon: Icons.inbox_outlined,
        text: 'Brak rozkazów wydanych ${formatOrderDate(_date)}.',
      );
    }

    final now = _now();
    final sorted = sortSpecialOrdersForBoard(orders);
    final waiting = orders.where((o) => o.awaitsAcknowledgement).length;
    return ListView.builder(
      // Dolny margines: ostatni wiersz nie może chować się pod przyciskiem
      // „Wydaj rozkaz".
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
      itemCount: sorted.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Text(
              waiting == 0
                  ? 'Wszystkie rozkazy przyjęte lub odwołane (${orders.length})'
                  : 'Czeka na potwierdzenie: $waiting z ${orders.length}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          );
        }
        final order = sorted[index - 1];
        return SpecialOrderBoardRow(
          key: ValueKey('order-row-${order.id}'),
          order: order,
          now: now,
          onTap: () => _openDetail(order, issuer),
        );
      },
    );
  }
}

/// Jeden rozkaz na tablicy: co, komu, kiedy i co się z nim stało.
class SpecialOrderBoardRow extends StatelessWidget {
  final SpecialOrder order;
  final DateTime now;
  final VoidCallback onTap;

  const SpecialOrderBoardRow({super.key, required this.order, required this.now, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final overdue = isSpecialOrderOverdue(order, now);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      // Długo nieprzyjęty rozkaz: gruba ramka, ikona ostrzeżenia i zdanie
      // „Brak potwierdzenia od …" — nigdy sam kolor.
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: overdue ? scheme.error : Colors.transparent, width: 2),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Na szerokim ekranie stan stoi po prawej od tytułu; na telefonie
              // (albo przy powiększonej czcionce) spada pod tytuł, zamiast
              // ściskać go do kilku liter na linię.
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Text(
                      '${order.kind.code} nr ${order.number} · poc. ${order.trainLabel}',
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                    ),
                    FittedBox(fit: BoxFit.scaleDown, child: SpecialOrderStatusChip(order.status)),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Adresat: ${order.recipientName} · ${order.place.code} · '
                'wydał ${order.issuedByName}, godz. ${formatOrderTime(order.issuedAt)}',
                style: const TextStyle(fontSize: 16),
              ),
              const SizedBox(height: 4),
              _outcome(scheme, overdue),
            ],
          ),
        ),
      ),
    );
  }

  Widget _outcome(ColorScheme scheme, bool overdue) {
    switch (order.status) {
      case SpecialOrderStatus.issued:
        final waited = formatOrderWaiting(specialOrderWaiting(order, now) ?? Duration.zero);
        if (!overdue) return Text('Czeka na potwierdzenie od: $waited', style: const TextStyle(fontSize: 16));
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_rounded, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Brak potwierdzenia od: $waited',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: scheme.error),
              ),
            ),
          ],
        );
      case SpecialOrderStatus.acknowledged:
        final at = order.acknowledgedAt;
        return Text(
          'Otrzymał ${order.acknowledgedByName}${at == null ? '' : ', godz. ${formatOrderTime(at)}'}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        );
      case SpecialOrderStatus.revoked:
        final at = order.revokedAt;
        return Text(
          'Odwołał ${order.revokedByName}${at == null ? '' : ', godz. ${formatOrderTime(at)}'}'
          '${order.revokeReason.isEmpty ? '' : ' — ${order.revokeReason}'}',
          style: const TextStyle(fontSize: 16),
        );
    }
  }
}

class _CenteredState extends StatelessWidget {
  final IconData icon;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool isError;

  const _CenteredState({required this.icon, required this.text, this.actionLabel, this.onAction, this.isError = false});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: isError ? scheme.error : scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
            if (actionLabel != null) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: onAction,
                icon: const Icon(Icons.refresh),
                label: Text(actionLabel!, style: const TextStyle(fontSize: 16)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Szczegóły wydanego rozkazu: pełny dokument (ten sam tekst, który widzi
/// maszynista) i to, co wydający może z nim zrobić — odwołać albo wydać taki
/// sam innemu pociągowi. Stan odświeża się na żywo, więc po wydaniu rozkazu
/// można tu po prostu czekać na „Potwierdzony".
class SpecialOrderDetailScreen extends StatefulWidget {
  final String orderId;

  /// Dzień rozkazu (yyyy-MM-dd) — po nim słuchamy zmian na żywo.
  final String orderDate;

  /// Rozkaz znany w chwili otwarcia (z tablicy albo świeżo wydany), żeby
  /// treść była na ekranie od razu, bez czekania na pierwszy odczyt.
  final SpecialOrder? initialOrder;
  final SpecialOrderSyncService? service;
  final ShiftRepository? shiftRepository;
  final AppUser? issuer;
  final DateTime Function()? now;

  const SpecialOrderDetailScreen({
    super.key,
    required this.orderId,
    required this.orderDate,
    this.initialOrder,
    this.service,
    this.shiftRepository,
    this.issuer,
    this.now,
  });

  @override
  State<SpecialOrderDetailScreen> createState() => _SpecialOrderDetailScreenState();
}

class _SpecialOrderDetailScreenState extends State<SpecialOrderDetailScreen> {
  late final SpecialOrderSyncService _service = widget.service ?? SpecialOrderSyncService();
  late SpecialOrder? _order = widget.initialOrder;

  StreamSubscription<List<SpecialOrder>>? _sub;
  Object? _loadError;

  /// Odczyt się udał, ale rozkazu w nim nie ma (usunięty przez
  /// administratora).
  bool _gone = false;

  /// Stan na ekranie pochodzi z bazy, a nie tylko z chwili otwarcia.
  bool _live = false;

  bool _revoking = false;
  String? _revokeError;

  /// Powód z nieudanej próby — „Ponów" nie każe wpisywać go drugi raz.
  String _pendingReason = '';
  Timer? _ticker;

  DateTime _now() => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _subscribe();
    _ticker = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _ticker?.cancel();
    super.dispose();
  }

  void _subscribe() {
    _sub?.cancel();
    _loadError = null;
    _sub = _service.watchIssuedOn(widget.orderDate).listen(
      (orders) {
        if (!mounted) return;
        SpecialOrder? found;
        for (final o in orders) {
          if (o.id == widget.orderId) found = o;
        }
        setState(() {
          _loadError = null;
          _live = true;
          _gone = found == null;
          if (found != null) {
            _order = found;
            // Odwołanie jednak doszło (np. po przekroczeniu limitu czasu) —
            // komunikat o błędzie przestał być prawdą.
            if (found.status == SpecialOrderStatus.revoked) _revokeError = null;
          }
        });
      },
      onError: (Object e) {
        if (!mounted) return;
        setState(() {
          _loadError = e;
          _live = false;
        });
      },
    );
  }

  Future<void> _revoke(SpecialOrder order, AppUser issuer, {String? reason}) async {
    if (_revoking) return;
    final chosen = reason ?? await showDialog<String>(context: context, builder: (_) => _RevokeDialog(order: order));
    if (chosen == null || !mounted) return;
    setState(() {
      _revoking = true;
      _revokeError = null;
      _pendingReason = chosen;
    });
    try {
      await _service.revoke(
        order.id,
        // Reguły przyjmują odwołanie wyłącznie podpisane własnym uid.
        byUid: issuer.uid,
        byName: specialOrderIssuerName(issuer),
        at: _now(),
        reason: chosen.trim(),
      );
      if (!mounted) return;
      setState(() => _revoking = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('Rozkaz ${order.kind.code} nr ${order.number} odwołany')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _revoking = false;
        _revokeError = describeSpecialOrderError(e);
      });
    }
  }

  void _issueSame(SpecialOrder order, AppUser issuer) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SpecialOrderIssueScreen(
          service: _service,
          shiftRepository: widget.shiftRepository,
          issuer: issuer,
          now: widget.now,
          copyFrom: order,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final issuer = resolveSpecialOrderIssuer(context, widget.issuer);
    final allowed = issuer != null && issuer.can(Capability.issueSpecialOrders);
    final order = _order;
    return Scaffold(
      appBar: AppBar(
        title: Text(order == null ? 'Rozkaz szczególny' : 'Rozkaz ${order.kind.code} nr ${order.number}'),
      ),
      body: !allowed ? const SpecialOrdersNoAccess() : _body(order, issuer),
    );
  }

  Widget _body(SpecialOrder? order, AppUser issuer) {
    final loadError = _loadError;
    if (order == null || _gone) {
      if (loadError != null) {
        return _CenteredState(
          icon: Icons.cloud_off,
          text: describeSpecialOrderLoadError(loadError),
          actionLabel: 'Ponów',
          onAction: () => setState(_subscribe),
          isError: true,
        );
      }
      if (_gone) {
        return const _CenteredState(icon: Icons.search_off, text: 'Tego rozkazu nie ma już w bazie.');
      }
      return const Center(child: CircularProgressIndicator());
    }

    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (loadError != null)
                _Banner(
                  icon: Icons.cloud_off,
                  color: scheme.error,
                  text: 'Nie udało się odświeżyć stanu rozkazu (brak sieci?). Stan poniżej może być nieaktualny.',
                  actionLabel: 'Ponów',
                  onAction: () => setState(_subscribe),
                )
              else
                _statusBanner(order, scheme),
              const SizedBox(height: 8),
              SpecialOrderDocument(order),
              const SizedBox(height: 12),
              if (_revokeError != null) ...[
                _Banner(
                  key: const ValueKey('revoke-error'),
                  icon: Icons.error_outline,
                  color: scheme.error,
                  text: 'Rozkaz NIE został odwołany. ${_revokeError!}',
                  actionLabel: 'Ponów odwołanie',
                  onAction: _revoking ? null : () => _revoke(order, issuer, reason: _pendingReason),
                ),
                const SizedBox(height: 12),
              ],
              if (order.status != SpecialOrderStatus.revoked)
                OutlinedButton.icon(
                  key: const ValueKey('revoke-order'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 56),
                    foregroundColor: scheme.error,
                    side: BorderSide(color: scheme.error),
                  ),
                  onPressed: _revoking ? null : () => _revoke(order, issuer),
                  icon: _revoking
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.block),
                  label: Text(_revoking ? 'Odwołuję rozkaz…' : 'Odwołaj rozkaz', style: const TextStyle(fontSize: 16)),
                ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                key: const ValueKey('issue-same'),
                style: FilledButton.styleFrom(minimumSize: const Size(48, 56)),
                onPressed: () => _issueSame(order, issuer),
                icon: const Icon(Icons.copy_all),
                label: const Text('Wydaj taki sam innemu pociągowi', style: TextStyle(fontSize: 16)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Duży, jednoznaczny stan nad dokumentem — ikona i zdanie, nie sam kolor.
  /// Po wydaniu rozkazu wydający patrzy właśnie tutaj.
  Widget _statusBanner(SpecialOrder order, ColorScheme scheme) {
    final style = specialOrderStatusStyle(order.status);
    final now = _now();
    switch (order.status) {
      case SpecialOrderStatus.issued:
        final waited = formatOrderWaiting(specialOrderWaiting(order, now) ?? Duration.zero);
        final overdue = isSpecialOrderOverdue(order, now);
        return _Banner(
          key: const ValueKey('order-status'),
          icon: overdue ? Icons.warning_amber_rounded : style.icon,
          color: overdue ? scheme.error : style.color,
          text: overdue
              ? 'Brak potwierdzenia od: $waited. ${order.recipientName} nie potwierdził jeszcze rozkazu.'
              : '${_live ? '' : 'Wydany. '}Czeka na potwierdzenie — ${order.recipientName}, od: $waited.',
        );
      case SpecialOrderStatus.acknowledged:
        return _Banner(
          key: const ValueKey('order-status'),
          icon: style.icon,
          color: style.color,
          text: specialOrderAcknowledgedMessage(order),
        );
      case SpecialOrderStatus.revoked:
        final at = order.revokedAt;
        return _Banner(
          key: const ValueKey('order-status'),
          icon: style.icon,
          color: style.color,
          text: 'Odwołany przez ${order.revokedByName}${at == null ? '' : ' o ${formatOrderTime(at)}'}. '
              'Treść zostaje do wglądu u obu stron.',
        );
    }
  }
}

class _Banner extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _Banner({super.key, required this.icon, required this.color, required this.text, this.actionLabel, this.onAction});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      // Zmiana stanu (np. „potwierdzony") ma być odczytana przez czytnik
      // ekranu bez przenoszenia fokusu.
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          border: Border.all(color: color, width: 2),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: color, size: 28),
                const SizedBox(width: 12),
                Expanded(child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600))),
              ],
            ),
            if (actionLabel != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: onAction,
                icon: const Icon(Icons.refresh),
                label: Text(actionLabel!, style: const TextStyle(fontSize: 16)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Potwierdzenie odwołania z opcjonalnym powodem. Zwraca powód (może być
/// pusty) albo `null`, gdy wydający się rozmyślił.
class _RevokeDialog extends StatefulWidget {
  final SpecialOrder order;

  const _RevokeDialog({required this.order});

  @override
  State<_RevokeDialog> createState() => _RevokeDialogState();
}

class _RevokeDialogState extends State<_RevokeDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    return AlertDialog(
      title: Text('Odwołać rozkaz ${order.kind.code} nr ${order.number}?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Pociąg ${order.trainLabel}, adresat: ${order.recipientName}.\n'
              'Maszynista zobaczy, że rozkaz jest odwołany. Odwołania nie da się cofnąć — '
              'treść zostaje do wglądu u obu stron.',
              style: const TextStyle(fontSize: 16),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('revoke-reason'),
              controller: _reason,
              textCapitalization: TextCapitalization.sentences,
              maxLength: 200,
              decoration: const InputDecoration(
                labelText: 'Powód (opcjonalnie)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Nie odwołuj', style: TextStyle(fontSize: 16)),
        ),
        FilledButton(
          key: const ValueKey('revoke-confirm'),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () => Navigator.of(context).pop(_reason.text),
          child: const Text('Odwołaj rozkaz', style: TextStyle(fontSize: 16)),
        ),
      ],
    );
  }
}

/// Przejście z ekranu wydawania na szczegóły świeżo wydanego rozkazu —
/// w miejsce formularza, żeby „wstecz" nie wracało do wypełnionego druku,
/// z którego dałoby się wydać ten sam rozkaz drugi raz.
Route<void> specialOrderDetailRoute({
  required SpecialOrder order,
  required SpecialOrderSyncService service,
  ShiftRepository? shiftRepository,
  AppUser? issuer,
  DateTime Function()? now,
}) =>
    MaterialPageRoute<void>(
      builder: (_) => SpecialOrderDetailScreen(
        orderId: order.id,
        orderDate: order.orderDate,
        initialOrder: order,
        service: service,
        shiftRepository: shiftRepository,
        issuer: issuer,
        now: now,
      ),
    );
