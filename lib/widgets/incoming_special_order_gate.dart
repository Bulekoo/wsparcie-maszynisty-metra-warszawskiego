import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/special_order.dart';
import '../models/special_order_template.dart';
import '../providers/special_order_provider.dart';
import '../screens/special_order_acknowledge_screen.dart';
import '../services/app_notification_service.dart';
import 'special_order_document.dart';

/// Jak długo po pojawieniu się (albo podmianie) pełnego ekranu przyciski
/// „Rozumiem" i „Odłóż" są nieaktywne. Pełny ekran wyskakuje bez
/// uprzedzenia, często dokładnie pod kciuk, który właśnie coś naciskał (np.
/// potwierdzenie odjazdu na zegarze punktualności) — bez tej zwłoki jedno
/// przypadkowe dotknięcie zamykało informację o odwołaniu, zanim maszynista
/// ją zobaczył.
const kSpecialOrderArmDelay = Duration(seconds: 1);

/// Co ile powtarzamy sygnał o odłożonym, wciąż niepotwierdzonym rozkazie.
const kSpecialOrderReminderInterval = Duration(minutes: 2);

/// Reakcja na zdarzenie rozkazu (wibracja, powiadomienie) — wstrzykiwana,
/// żeby testy nie dotykały wtyczek.
typedef SpecialOrderAlert = void Function(SpecialOrderEvent event);

/// Tytuł i treść powiadomienia o zdarzeniu — czysta funkcja, do testów.
({String title, String body}) specialOrderAlertText(SpecialOrderEvent event) {
  final order = event.order;
  final name = specialOrderShortTitle(order);
  final issued = 'Pociąg ${order.trainLabel}. Wydał: ${order.issuedByName}, godz. ${specialOrderClock(order.issuedAt)}.';
  switch (event.kind) {
    case SpecialOrderEventKind.received:
      return (title: '$name — potwierdź odbiór', body: issued);
    case SpecialOrderEventKind.reminder:
      return (title: '$name — nadal niepotwierdzony', body: issued);
    case SpecialOrderEventKind.revoked:
      return (
        title: '$name ODWOŁANY',
        body: [
          '${specialOrderRevokedByLabel(order)}.',
          if (order.revokeReason.isNotEmpty) 'Powód: ${order.revokeReason}',
        ].join(' '),
      );
  }
}

/// Domyślna reakcja: wibracja i lokalne powiadomienie. Bez dźwięku z
/// aplikacji — dźwięk daje samo powiadomienie, o ile system na to pozwala.
/// Wszystko best-effort: brak wibracji (web) czy zgody na powiadomienia nie
/// może niczego wywrócić, a rozkaz i tak stoi na pełnym ekranie albo na
/// stałym pasku.
void defaultSpecialOrderAlert(SpecialOrderEvent event) {
  final text = specialOrderAlertText(event);
  void bestEffort(Future<void> Function() action) {
    unawaited(Future.sync(action).catchError((Object e) {
      debugPrint('Sygnał o rozkazie szczególnym nie zadziałał: $e');
    }));
  }

  bestEffort(HapticFeedback.vibrate);
  bestEffort(() => AppNotificationService().show(title: text.title, body: text.body));
}

/// Bramka rozkazów szczególnych — opakowuje CAŁĄ aplikację (wpinana nad
/// nawigatorem, w `MaterialApp.builder`), żeby rozkaz dotarł do maszynisty
/// na dowolnym ekranie, także na zegarze punktualności.
///
///  - rozkaz czekający na potwierdzenie: pełny ekran z treścią i
///    potwierdzeniem; kilka — po kolei, w kolejności wydania, z licznikiem;
///  - „Odłóż" (maszynista prowadzi pociąg): pełny ekran znika, zostaje pasek
///    na górze każdego ekranu aż do potwierdzenia albo odwołania, a sygnał
///    powtarza się co [reminderInterval];
///  - rozkaz zaległy (patrz [kSpecialOrderStaleAfter]): sam NIE staje na
///    pełnym ekranie i nie daje sygnału — ma stały pasek, a dotknięcie paska
///    otwiera go do przeczytania i potwierdzenia;
///  - odwołanie rozkazu: jednorazowa informacja z „Rozumiem" — przed
///    czekającymi rozkazami, bo cofnięte zezwolenie jest pilniejsze;
///  - brak połączenia / zerwany nasłuch: nieblokujący pasek (tylko u kont,
///    które rozkazów się spodziewają albo jakiś mają).
///
/// Leży nad nawigatorem, więc NIE ma tu Overlay ani tras: żadnych dialogów,
/// podpowiedzi (Tooltip) ani pól tekstowych — tylko zwykłe widgety. Z tego
/// samego powodu systemowe „wstecz" trafia do nawigatora POD pełnym ekranem;
/// żeby je połknąć, aplikacja dostaje [covering].
class IncomingSpecialOrderGate extends StatefulWidget {
  final Widget child;

  /// Domyślnie provider z drzewa (Provider nad MaterialApp).
  final SpecialOrderProvider? provider;

  /// Domyślnie [defaultSpecialOrderAlert].
  final SpecialOrderAlert? alert;

  /// Bramka ustawia tu `true`, gdy pełny ekran (rozkaz albo odwołanie)
  /// przykrywa aplikację, i `false`, gdy nie przykrywa. Zmiana idzie PO
  /// klatce, w której przykrycie się zmieniło — nigdy w trakcie budowania —
  /// oraz (na `false`) po klatce, w której bramkę usunięto z drzewa albo
  /// podano jej inny notifier.
  final ValueNotifier<bool>? covering;

  /// Patrz [kSpecialOrderArmDelay]. Zero wyłącza zwłokę (testy).
  final Duration armDelay;

  /// Patrz [kSpecialOrderReminderInterval].
  final Duration reminderInterval;

  const IncomingSpecialOrderGate({
    super.key,
    required this.child,
    this.provider,
    this.alert,
    this.covering,
    this.armDelay = kSpecialOrderArmDelay,
    this.reminderInterval = kSpecialOrderReminderInterval,
  });

  @override
  State<IncomingSpecialOrderGate> createState() => _IncomingSpecialOrderGateState();
}

class _IncomingSpecialOrderGateState extends State<IncomingSpecialOrderGate> {
  SpecialOrderProvider? _provider;

  /// Rozkazy odłożone przez „Odłóż". Tylko na czas sesji: po ponownym
  /// uruchomieniu aplikacji niepotwierdzony rozkaz znów staje na pełnym
  /// ekranie — odłożenie to „nie teraz", a nie „nie pokazuj".
  final Set<String> _deferred = {};

  /// Zaległe rozkazy otwarte dotknięciem paska. Zaległy rozkaz jest domyślnie
  /// zamknięty (odwrotnie niż świeży), więc pamiętamy otwarte.
  final Set<String> _openedStale = {};

  /// Kolejka pełnego ekranu z ostatniego przebudowania i liczba rozkazów,
  /// które z niej zeszły — do licznika „Rozkaz 2 z 3".
  List<String> _queueIds = const [];
  int _handled = 0;

  /// Powtarzanie sygnału o odłożonych rozkazach; działa tylko, gdy są.
  Timer? _reminderTimer;

  /// Przykrycie z ostatniego build i to, czy jego publikacja w [covering]
  /// już czeka na koniec klatki.
  bool _covered = false;
  bool _coveringUpdateScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attach();
  }

  @override
  void didUpdateWidget(IncomingSpecialOrderGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.covering;
    if (old != null && !identical(old, widget.covering) && old.value) {
      // Odpięty notifier nie może zostać z „przykrywa" na zawsze.
      _releaseAfterFrame(old);
    }
    if (oldWidget.reminderInterval != widget.reminderInterval) {
      _reminderTimer?.cancel();
      _reminderTimer = null;
    }
    _attach();
    _syncReminder();
  }

  void _attach() {
    final provider = resolveSpecialOrderProvider(context, widget.provider);
    if (identical(provider, _provider)) return;
    _provider?.removeListener(_onProviderChanged);
    _provider = provider..addListener(_onProviderChanged);
    _deferred.clear();
    _openedStale.clear();
    _queueIds = const [];
    _handled = 0;
    _absorb();
  }

  @override
  void dispose() {
    _provider?.removeListener(_onProviderChanged);
    _reminderTimer?.cancel();
    // Bramka znika — nic już nie przykrywa aplikacji, „wstecz" ma znów
    // działać. Czekająca publikacja z _publishCovering sama się pominie
    // (mounted == false), więc wystarczy zdjąć „przykrywa".
    final covering = widget.covering;
    if (covering != null && covering.value) _releaseAfterFrame(covering);
    super.dispose();
  }

  /// Ustawia `false` po klatce, nie od razu. dispose (i didUpdateWidget)
  /// dzieje się w trakcie budowania drzewa: słuchacz nad bramką (aplikacja,
  /// która połyka „wstecz") przebudowałby się w chwili, gdy drzewo jest
  /// zablokowane — w trybie debug to wyjątek, a „wstecz" zostałoby
  /// zablokowane na stałe. Właściciel mógł jednak zwolnić notifier w tej
  /// samej klatce (zamykanie aplikacji); wtedy nie ma już kogo powiadamiać,
  /// a zapis do zwolnionego notifiera rzuca w trybie debug FlutterError —
  /// to jedyny błąd, jaki może stąd wyjść (wyjątki słuchaczy ChangeNotifier
  /// zgłasza sam, nie przekazuje dalej).
  static void _releaseAfterFrame(ValueNotifier<bool> notifier) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        notifier.value = false;
      } on FlutterError catch (_) {
        // Zwolniony razem z właścicielem — nic do zrobienia.
      }
    });
  }

  void _onProviderChanged() {
    if (mounted) setState(_absorb);
  }

  SpecialOrderAlert get _alert => widget.alert ?? defaultSpecialOrderAlert;

  /// Przyjmuje nowy stan providera: sygnalizuje zdarzenia (każde raz —
  /// kolejka providera oddaje je tylko raz) i porządkuje kolejkę.
  void _absorb() {
    final provider = _provider!;
    for (final event in provider.takeEvents()) {
      _alert(event);
    }
    final pendingIds = {for (final o in provider.pending) o.id};
    // Potwierdzony albo odwołany rozkaz nie jest już „odłożony".
    _deferred.removeWhere((id) => !pendingIds.contains(id));
    _openedStale.removeWhere((id) => !pendingIds.contains(id));
    _syncQueue();
    _syncReminder();
  }

  /// Rozkazy, które mają stać na pełnym ekranie, w kolejności wydania:
  /// świeże, o ile nie odłożone, i zaległe, o ile otwarte z paska.
  List<SpecialOrder> _fullScreenQueue() {
    final provider = _provider!;
    return [
      for (final o in provider.pending)
        if (provider.isStale(o) ? _openedStale.contains(o.id) : !_deferred.contains(o.id)) o,
    ];
  }

  /// Odłożone, wciąż niepotwierdzone i NIEzaległe — te mają pasek i
  /// powtarzany sygnał.
  List<SpecialOrder> _deferredFresh() {
    final provider = _provider!;
    return [
      for (final o in provider.pending)
        if (_deferred.contains(o.id) && !provider.isStale(o)) o,
    ];
  }

  void _syncQueue() {
    final ids = [for (final o in _fullScreenQueue()) o.id];
    final left = _queueIds.where((id) => !ids.contains(id)).length;
    _handled = ids.isEmpty ? 0 : _handled + left;
    _queueIds = ids;
  }

  /// Po „Odłóż" rozkaz nie może przeleżeć cicho całej służby: dopóki są
  /// odłożone rozkazy, sygnał wraca co [IncomingSpecialOrderGate.reminderInterval]
  /// — bez ponownego zasłaniania ekranu (maszynista odłożył, bo prowadzi).
  void _syncReminder() {
    if (_deferredFresh().isEmpty) {
      _reminderTimer?.cancel();
      _reminderTimer = null;
      return;
    }
    _reminderTimer ??= Timer.periodic(widget.reminderInterval, (_) => _remind());
  }

  void _remind() {
    final waiting = _deferredFresh();
    if (waiting.isEmpty) {
      // Odłożony rozkaz w międzyczasie stał się zaległy — ma własny pasek.
      _reminderTimer?.cancel();
      _reminderTimer = null;
      if (mounted) setState(() {});
      return;
    }
    // Jeden sygnał na raz (najstarszy rozkaz); pasek wymienia wszystkie.
    _alert(SpecialOrderEvent(SpecialOrderEventKind.reminder, waiting.first));
  }

  /// „Odłóż" / „Zamknij": pełny ekran znika, zostaje pasek.
  void _defer(SpecialOrder order) {
    setState(() {
      if (_provider!.isStale(order)) {
        _openedStale.remove(order.id);
      } else {
        _deferred.add(order.id);
      }
      _syncQueue();
      _syncReminder();
    });
  }

  void _reopenDeferred() {
    setState(() {
      _deferred.clear();
      _syncQueue();
      _syncReminder();
    });
  }

  void _openStale() {
    setState(() {
      _openedStale.addAll([for (final o in _provider!.stalePending) o.id]);
      _syncQueue();
    });
  }

  /// Publikuje przykrycie w [IncomingSpecialOrderGate.covering] — po klatce,
  /// bo słuchacz (aplikacja) może w odpowiedzi przebudować coś nad bramką,
  /// a tego nie wolno robić w trakcie budowania.
  void _publishCovering(bool covered) {
    _covered = covered;
    final notifier = widget.covering;
    if (notifier == null || notifier.value == covered || _coveringUpdateScheduled) return;
    _coveringUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _coveringUpdateScheduled = false;
      if (mounted) widget.covering?.value = _covered;
    });
  }

  @override
  Widget build(BuildContext context) {
    final provider = _provider!;
    final queue = _fullScreenQueue();
    final deferred = _deferredFresh();
    final staleClosed = [
      for (final o in provider.stalePending)
        if (!_openedStale.contains(o.id)) o,
    ];
    final notices = provider.revocationNotices;
    final notice = notices.isEmpty ? null : notices.first;
    final current = notice == null && queue.isNotEmpty ? queue.first : null;
    final covered = notice != null || current != null;
    _publishCovering(covered);

    // Ostrzeżenia o łączności tylko tam, gdzie mają znaczenie: u kont, które
    // rozkazów się spodziewają, albo takich, które jakiś rozkaz mają.
    final watchesConnection = provider.expectsOrders || provider.orders.isNotEmpty;
    final streamError = watchesConnection ? provider.streamError : null;
    final offline = watchesConnection && streamError == null && provider.offline;

    final bars = <_BarSpec>[
      if (streamError != null)
        _BarSpec(
          key: const ValueKey('special-orders-stream-error-bar'),
          background: const Color(0xFFB71C1C),
          foreground: Colors.white,
          icon: Icons.cloud_off,
          text: 'Rozkazy szczególne nie odświeżają się — dotknij, aby ponowić',
          onTap: provider.retry,
        ),
      if (offline)
        // Bez akcji: Firestore sam wznawia połączenie, nie ma czego ponawiać.
        const _BarSpec(
          key: ValueKey('special-orders-offline-bar'),
          background: Color(0xFFBF360C),
          foreground: Colors.white,
          icon: Icons.wifi_off,
          text: 'Brak połączenia — nowe rozkazy mogą nie docierać',
        ),
      if (staleClosed.isNotEmpty)
        _BarSpec(
          key: const ValueKey('special-orders-stale-bar'),
          background: const Color(0xFFFFB74D),
          foreground: Colors.black,
          icon: Icons.history,
          text: _staleLabel(staleClosed),
          onTap: _openStale,
        ),
      if (deferred.isNotEmpty)
        _BarSpec(
          key: const ValueKey('special-orders-deferred-bar'),
          background: const Color(0xFFFFC107),
          foreground: Colors.black,
          icon: Icons.assignment_late,
          text: _deferredLabel(deferred),
          onTap: _reopenDeferred,
        ),
    ];

    return Stack(
      fit: StackFit.expand,
      children: [
        // Stały układ (paski + aplikacja), żeby pojawienie się paska nie
        // przebudowało nawigatora pod spodem od zera.
        Column(
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, bar) in bars.indexed)
                  // Tylko pierwszy pasek odsuwa się od paska stanu systemu.
                  _TopBar(key: bar.key, spec: bar, safeTop: i == 0),
              ],
            ),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                // Pasek zajął już miejsce pod paskiem stanu systemu.
                removeTop: bars.isNotEmpty,
                child: IgnorePointer(
                  ignoring: covered,
                  child: ExcludeFocus(
                    excluding: covered,
                    child: ExcludeSemantics(excluding: covered, child: widget.child),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (notice != null)
          _RevocationNoticePage(
            key: ValueKey('revoked-${notice.id}'),
            order: notice,
            remaining: notices.length,
            armDelay: widget.armDelay,
            onUnderstood: () => provider.dismissRevocation(notice.id),
          )
        else if (current != null)
          _IncomingOrderPage(
            key: ValueKey('incoming-${current.id}'),
            order: current,
            provider: provider,
            stale: provider.isStale(current),
            position: _handled + 1,
            total: _handled + queue.length,
            armDelay: widget.armDelay,
            onDefer: () => _defer(current),
          ),
      ],
    );
  }

  static String _short(SpecialOrder o) => '${o.kind.code} nr ${o.number}';

  static String _deferredLabel(List<SpecialOrder> deferred) {
    if (deferred.length == 1) return 'Niepotwierdzony rozkaz ${_short(deferred.first)} — dotknij';
    return 'Niepotwierdzone rozkazy: ${deferred.length} (${deferred.map(_short).join(', ')}) — dotknij';
  }

  static String _staleLabel(List<SpecialOrder> stale) {
    String dated(SpecialOrder o) => '${_short(o)} z ${specialOrderShortDate(o.issuedAt)}';
    if (stale.length == 1) return 'Zaległy niepotwierdzony rozkaz ${dated(stale.first)} — dotknij';
    return 'Zaległe niepotwierdzone rozkazy: ${stale.length} (${stale.map(dated).join(', ')}) — dotknij';
  }
}

/// Opis jednego paska nad aplikacją. [onTap] puste = pasek tylko informuje.
class _BarSpec {
  final Key key;
  final Color background;
  final Color foreground;
  final IconData icon;
  final String text;
  final VoidCallback? onTap;

  const _BarSpec({
    required this.key,
    required this.background,
    required this.foreground,
    required this.icon,
    required this.text,
    this.onTap,
  });
}

/// Stały pasek nad aplikacją: ikona + słowa; pasek z akcją jest w całości
/// przyciskiem (i ma strzałkę), informacyjny — nie.
class _TopBar extends StatelessWidget {
  final _BarSpec spec;
  final bool safeTop;

  const _TopBar({super.key, required this.spec, required this.safeTop});

  @override
  Widget build(BuildContext context) {
    final foreground = spec.foreground;
    return Material(
      color: spec.background,
      child: InkWell(
        onTap: spec.onTap,
        child: SafeArea(
          top: safeTop,
          bottom: false,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Icon(spec.icon, color: foreground, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      spec.text,
                      style: TextStyle(color: foreground, fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                  ),
                  if (spec.onTap != null) Icon(Icons.chevron_right, color: foreground, size: 28),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Zwłoka uzbrojenia przycisków pełnego ekranu (patrz
/// [kSpecialOrderArmDelay]). Stan żyje w State strony, a strona ma klucz z
/// identyfikatorem rozkazu — każda NOWA strona (także podmieniona w jednej
/// klatce: rozkaz → odwołanie, odwołanie → następne odwołanie, rozkaz →
/// następny rozkaz) zaczyna więc nieuzbrojona.
mixin _ArmsAfterDelay<T extends StatefulWidget> on State<T> {
  Duration get armDelay;

  Timer? _armTimer;
  bool _armed = false;

  /// Czy przyciski zamykające stronę już działają.
  bool get armed => _armed;

  @override
  void initState() {
    super.initState();
    if (armDelay <= Duration.zero) {
      _armed = true;
      return;
    }
    _armTimer = Timer(armDelay, () {
      if (mounted) setState(() => _armed = true);
    });
  }

  @override
  void dispose() {
    _armTimer?.cancel();
    super.dispose();
  }
}

/// Nagłówek pełnego ekranu — kolor, ikona i słowa mówią, co to za ekran.
class _PageHeader extends StatelessWidget {
  final Color background;
  final Color foreground;
  final IconData icon;
  final String title;
  final String subtitle;

  /// „Wydany 29.11.2026, godz. 14:05" — na każdej stronie, żeby rozkaz z
  /// innego dnia nie wyglądał jak świeży.
  final String issued;
  final String? counter;

  const _PageHeader({
    required this.background,
    required this.foreground,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.issued,
    this.counter,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: background,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Icon(icon, color: foreground, size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: TextStyle(color: foreground, fontSize: 20, fontWeight: FontWeight.bold)),
                    Text(subtitle, style: TextStyle(color: foreground, fontSize: 17)),
                    Text(issued, style: TextStyle(color: foreground, fontSize: 17, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
              if (counter != null) ...[
                const SizedBox(width: 12),
                Text(counter!, style: TextStyle(color: foreground, fontSize: 17, fontWeight: FontWeight.bold)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Pełny ekran rozkazu czekającego na potwierdzenie.
class _IncomingOrderPage extends StatefulWidget {
  final SpecialOrder order;
  final SpecialOrderProvider provider;

  /// Rozkaz zaległy, otwarty z paska — inny nagłówek i „Zamknij".
  final bool stale;
  final int position;
  final int total;
  final Duration armDelay;
  final VoidCallback onDefer;

  const _IncomingOrderPage({
    super.key,
    required this.order,
    required this.provider,
    required this.stale,
    required this.position,
    required this.total,
    required this.armDelay,
    required this.onDefer,
  });

  @override
  State<_IncomingOrderPage> createState() => _IncomingOrderPageState();
}

class _IncomingOrderPageState extends State<_IncomingOrderPage> with _ArmsAfterDelay {
  /// Czy pod krawędzią ekranu jest jeszcze treść. Służy WYŁĄCZNIE do
  /// podpowiedzi „przewiń w dół" — o tym, czy wolno potwierdzić, decyduje
  /// układ (przycisk leży pod treścią), nie ten pomiar.
  bool _moreBelow = false;

  // Własny kontroler: nad nawigatorem nie ma PrimaryScrollController, a
  // Scrollbar i lista muszą dzielić ten sam.
  final _scroll = ScrollController();

  @override
  Duration get armDelay => widget.armDelay;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _onMetrics(ScrollMetrics metrics) {
    final more = metrics.extentAfter > 24;
    if (more != _moreBelow && mounted) setState(() => _moreBelow = more);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    final stale = widget.stale;
    final scheme = Theme.of(context).colorScheme;
    final deferLabel = stale ? 'Zamknij' : 'Odłóż — potwierdzę później';
    return Material(
      color: scheme.surface,
      child: Column(
        children: [
          _PageHeader(
            background: stale ? const Color(0xFFFFB74D) : const Color(0xFFFFC107),
            foreground: Colors.black,
            icon: stale ? Icons.history : Icons.assignment_late,
            title: stale ? 'ZALEGŁY ROZKAZ — NIEPOTWIERDZONY' : 'ROZKAZ DO POTWIERDZENIA',
            subtitle: '${order.kind.code} nr ${order.number} · pociąg ${order.trainLabel}',
            issued: specialOrderIssuedLabel(order),
            counter: widget.total > 1 ? 'Rozkaz ${widget.position} z ${widget.total}' : null,
          ),
          Expanded(
            child: NotificationListener<ScrollMetricsNotification>(
              onNotification: (n) => _onMetrics(n.metrics),
              child: NotificationListener<ScrollNotification>(
                onNotification: (n) => _onMetrics(n.metrics),
                child: Scrollbar(
                  controller: _scroll,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    padding: const EdgeInsets.all(12),
                    child: SpecialOrderAcknowledgePanel(order: order, provider: widget.provider, textScale: 1.25),
                  ),
                ),
              ),
            ),
          ),
          Material(
            color: scheme.surfaceContainerHigh,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                // „Odłóż" zajmuje LEWĄ połowę, „Rozumiem" na stronie odwołania
                // — prawą: nawet gdy strony podmienią się pod palcem, te dwa
                // przyciski nigdy nie leżą w tym samym miejscu.
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: armed ? widget.onDefer : null,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(56),
                          textStyle: Theme.of(context)
                              .textTheme
                              .labelLarge
                              ?.copyWith(fontSize: 17, fontWeight: FontWeight.w600),
                        ),
                        icon: Icon(armed ? Icons.schedule : Icons.hourglass_top),
                        label: Text(
                          armed ? deferLabel : '${stale ? 'Zamknij' : 'Odłóż'} (za chwilę)',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _moreBelow
                          ? Row(
                              children: [
                                const Icon(Icons.arrow_downward, size: 20),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    'Potwierdzenie jest pod treścią rozkazu — przewiń w dół',
                                    style: TextStyle(fontSize: 16, color: scheme.onSurface),
                                  ),
                                ),
                              ],
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Jednorazowa informacja o odwołaniu rozkazu.
class _RevocationNoticePage extends StatefulWidget {
  final SpecialOrder order;

  /// Ile informacji o odwołaniu czeka (razem z tą).
  final int remaining;
  final Duration armDelay;
  final VoidCallback onUnderstood;

  const _RevocationNoticePage({
    super.key,
    required this.order,
    required this.remaining,
    required this.armDelay,
    required this.onUnderstood,
  });

  @override
  State<_RevocationNoticePage> createState() => _RevocationNoticePageState();
}

class _RevocationNoticePageState extends State<_RevocationNoticePage> with _ArmsAfterDelay {
  final _scroll = ScrollController();

  @override
  Duration get armDelay => widget.armDelay;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    final remaining = widget.remaining;
    final scheme = Theme.of(context).colorScheme;
    final at = order.revokedAt;
    return Material(
      color: scheme.surface,
      child: Column(
        children: [
          _PageHeader(
            background: const Color(0xFFB71C1C),
            foreground: Colors.white,
            icon: Icons.block,
            title: 'ROZKAZ ODWOŁANY',
            subtitle: '${order.kind.code} nr ${order.number} · pociąg ${order.trainLabel}',
            issued: specialOrderIssuedLabel(order),
            counter: remaining > 1 ? 'Odwołane: $remaining' : null,
          ),
          Expanded(
            child: Scrollbar(
              controller: _scroll,
              child: SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${specialOrderShortTitle(order)} został ODWOŁANY',
                      style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, height: 1.2),
                    ),
                    const SizedBox(height: 12),
                    if (at != null) Text('Godz. ${specialOrderClock(at)}', style: const TextStyle(fontSize: 20)),
                    Text('Odwołał: ${order.revokedByName}', style: const TextStyle(fontSize: 20)),
                    Text(
                      order.revokeReason.isEmpty ? 'Powodu nie podano.' : 'Powód: ${order.revokeReason}',
                      style: const TextStyle(fontSize: 20),
                    ),
                    const SizedBox(height: 16),
                    // Treść zostaje do wglądu — maszynista ma widzieć, CO
                    // przestało obowiązywać (dokument sam ją przekreśla).
                    SpecialOrderDocument(order, textScale: 1.1),
                  ],
                ),
              ),
            ),
          ),
          Material(
            color: scheme.surfaceContainerHigh,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(12),
                // „Rozumiem" w PRAWEJ połowie — patrz „Odłóż" na stronie
                // rozkazu (lewa połowa).
                child: Row(
                  children: [
                    Expanded(
                      child: remaining > 1
                          ? Text(
                              'Kolejne odwołania: ${remaining - 1}',
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: scheme.onSurface),
                            )
                          : const SizedBox.shrink(),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: armed ? widget.onUnderstood : null,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(64),
                          textStyle: Theme.of(context)
                              .textTheme
                              .labelLarge
                              ?.copyWith(fontSize: 20, fontWeight: FontWeight.bold),
                        ),
                        icon: Icon(armed ? Icons.check : Icons.hourglass_top, size: 28),
                        label: Text(armed ? 'Rozumiem' : 'Rozumiem (za chwilę)', textAlign: TextAlign.center),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
