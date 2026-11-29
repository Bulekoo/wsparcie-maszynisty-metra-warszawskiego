import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/special_order.dart';
import '../models/special_order_template.dart';
import '../providers/special_order_provider.dart';
import '../screens/special_order_acknowledge_screen.dart';
import '../services/app_notification_service.dart';
import 'special_order_document.dart';

/// Reakcja na zdarzenie rozkazu (dźwięk, wibracja, powiadomienie) —
/// wstrzykiwana, żeby testy nie dotykały wtyczek.
typedef SpecialOrderAlert = void Function(SpecialOrderEvent event);

/// Tytuł i treść powiadomienia o zdarzeniu — czysta funkcja, do testów.
({String title, String body}) specialOrderAlertText(SpecialOrderEvent event) {
  final order = event.order;
  final name = specialOrderShortTitle(order);
  switch (event.kind) {
    case SpecialOrderEventKind.received:
      return (
        title: '$name — potwierdź odbiór',
        body: 'Pociąg ${order.trainLabel}. Wydał: ${order.issuedByName}, godz. ${specialOrderClock(order.issuedAt)}.',
      );
    case SpecialOrderEventKind.revoked:
      final at = order.revokedAt;
      return (
        title: '$name ODWOŁANY',
        body: [
          'Odwołał: ${order.revokedByName}${at == null ? '' : ', godz. ${specialOrderClock(at)}'}.',
          if (order.revokeReason.isNotEmpty) 'Powód: ${order.revokeReason}',
        ].join(' '),
      );
  }
}

/// Domyślna reakcja: wibracja, dźwięk systemowy i lokalne powiadomienie.
/// Wszystko best-effort — rozkaz i tak stoi na pełnym ekranie, więc brak
/// wibracji (web) czy zgody na powiadomienia nie może niczego wywrócić.
void defaultSpecialOrderAlert(SpecialOrderEvent event) {
  final text = specialOrderAlertText(event);
  void bestEffort(Future<void> Function() action) {
    unawaited(Future.sync(action).catchError((Object e) {
      debugPrint('Sygnał o rozkazie szczególnym nie zadziałał: $e');
    }));
  }

  bestEffort(HapticFeedback.vibrate);
  bestEffort(() => SystemSound.play(SystemSoundType.alert));
  bestEffort(() => AppNotificationService().show(title: text.title, body: text.body));
}

/// Bramka rozkazów szczególnych — opakowuje CAŁĄ aplikację (wpinana nad
/// nawigatorem, w `MaterialApp.builder`), żeby rozkaz dotarł do maszynisty
/// na dowolnym ekranie, także na zegarze punktualności.
///
///  - rozkaz czekający na potwierdzenie: pełny ekran z treścią i
///    potwierdzeniem; kilka — po kolei, w kolejności wydania, z licznikiem;
///  - „Odłóż" (maszynista prowadzi pociąg): pełny ekran znika, zostaje pasek
///    na górze każdego ekranu aż do potwierdzenia albo odwołania;
///  - odwołanie rozkazu: jednorazowa informacja z „Rozumiem" — przed
///    czekającymi rozkazami, bo cofnięte zezwolenie jest pilniejsze.
///
/// Leży nad nawigatorem, więc NIE ma tu Overlay ani tras: żadnych dialogów,
/// podpowiedzi (Tooltip) ani pól tekstowych — tylko zwykłe widgety.
class IncomingSpecialOrderGate extends StatefulWidget {
  final Widget child;

  /// Domyślnie provider z drzewa (Provider nad MaterialApp).
  final SpecialOrderProvider? provider;

  /// Domyślnie [defaultSpecialOrderAlert].
  final SpecialOrderAlert? alert;

  const IncomingSpecialOrderGate({super.key, required this.child, this.provider, this.alert});

  @override
  State<IncomingSpecialOrderGate> createState() => _IncomingSpecialOrderGateState();
}

class _IncomingSpecialOrderGateState extends State<IncomingSpecialOrderGate> {
  SpecialOrderProvider? _provider;

  /// Rozkazy odłożone przez „Odłóż". Tylko na czas sesji: po ponownym
  /// uruchomieniu aplikacji niepotwierdzony rozkaz znów staje na pełnym
  /// ekranie — odłożenie to „nie teraz", a nie „nie pokazuj".
  final Set<String> _deferred = {};

  /// Kolejka pełnego ekranu z ostatniego przebudowania i liczba rozkazów,
  /// które z niej zeszły — do licznika „Rozkaz 2 z 3".
  List<String> _queueIds = const [];
  int _handled = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attach();
  }

  @override
  void didUpdateWidget(IncomingSpecialOrderGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    _attach();
  }

  void _attach() {
    final provider = resolveSpecialOrderProvider(context, widget.provider);
    if (identical(provider, _provider)) return;
    _provider?.removeListener(_onProviderChanged);
    _provider = provider..addListener(_onProviderChanged);
    _deferred.clear();
    _queueIds = const [];
    _handled = 0;
    _absorb();
  }

  @override
  void dispose() {
    _provider?.removeListener(_onProviderChanged);
    super.dispose();
  }

  void _onProviderChanged() {
    if (mounted) setState(_absorb);
  }

  /// Przyjmuje nowy stan providera: sygnalizuje zdarzenia (każde raz —
  /// kolejka providera oddaje je tylko raz) i porządkuje kolejkę.
  void _absorb() {
    final provider = _provider!;
    final alert = widget.alert ?? defaultSpecialOrderAlert;
    for (final event in provider.takeEvents()) {
      alert(event);
    }
    final pendingIds = {for (final o in provider.pending) o.id};
    // Potwierdzony albo odwołany rozkaz nie jest już „odłożony".
    _deferred.removeWhere((id) => !pendingIds.contains(id));
    _syncQueue();
  }

  void _syncQueue() {
    final ids = [
      for (final o in _provider!.pending)
        if (!_deferred.contains(o.id)) o.id,
    ];
    final left = _queueIds.where((id) => !ids.contains(id)).length;
    _handled = ids.isEmpty ? 0 : _handled + left;
    _queueIds = ids;
  }

  void _defer(String orderId) {
    setState(() {
      _deferred.add(orderId);
      _syncQueue();
    });
  }

  void _reopenDeferred() {
    setState(() {
      _deferred.clear();
      _syncQueue();
    });
  }

  @override
  Widget build(BuildContext context) {
    final provider = _provider!;
    final pending = provider.pending;
    final queue = [for (final o in pending) if (!_deferred.contains(o.id)) o];
    final deferred = [for (final o in pending) if (_deferred.contains(o.id)) o];
    final notices = provider.revocationNotices;
    final notice = notices.isEmpty ? null : notices.first;
    final current = notice == null && queue.isNotEmpty ? queue.first : null;
    final covered = notice != null || current != null;
    final streamError = provider.streamError;
    final hasBar = deferred.isNotEmpty || streamError != null;

    return Stack(
      fit: StackFit.expand,
      children: [
        // Stały układ (pasek + aplikacja), żeby pojawienie się paska nie
        // przebudowało nawigatora pod spodem od zera.
        Column(
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (streamError != null)
                  _TopBar(
                    key: const ValueKey('special-orders-stream-error-bar'),
                    background: const Color(0xFFB71C1C),
                    foreground: Colors.white,
                    icon: Icons.cloud_off,
                    text: 'Rozkazy szczególne nie odświeżają się — dotknij, aby ponowić',
                    safeTop: true,
                    onTap: provider.retry,
                  ),
                if (deferred.isNotEmpty)
                  _TopBar(
                    key: const ValueKey('special-orders-deferred-bar'),
                    background: const Color(0xFFFFC107),
                    foreground: Colors.black,
                    icon: Icons.assignment_late,
                    text: _deferredLabel(deferred),
                    safeTop: streamError == null,
                    onTap: _reopenDeferred,
                  ),
              ],
            ),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                // Pasek zajął już miejsce pod paskiem stanu systemu.
                removeTop: hasBar,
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
            onUnderstood: () => provider.dismissRevocation(notice.id),
          )
        else if (current != null)
          _IncomingOrderPage(
            key: ValueKey('incoming-${current.id}'),
            order: current,
            provider: provider,
            position: _handled + 1,
            total: _handled + queue.length,
            onDefer: () => _defer(current.id),
          ),
      ],
    );
  }

  static String _deferredLabel(List<SpecialOrder> deferred) {
    String short(SpecialOrder o) => '${o.kind.code} nr ${o.number}';
    if (deferred.length == 1) return 'Niepotwierdzony rozkaz ${short(deferred.first)} — dotknij';
    return 'Niepotwierdzone rozkazy: ${deferred.length} (${deferred.map(short).join(', ')}) — dotknij';
  }
}

/// Stały pasek nad aplikacją: ikona + słowa, cały pasek jest przyciskiem.
class _TopBar extends StatelessWidget {
  final Color background;
  final Color foreground;
  final IconData icon;
  final String text;
  final bool safeTop;
  final VoidCallback onTap;

  const _TopBar({
    super.key,
    required this.background,
    required this.foreground,
    required this.icon,
    required this.text,
    required this.safeTop,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: background,
      child: InkWell(
        onTap: onTap,
        child: SafeArea(
          top: safeTop,
          bottom: false,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Icon(icon, color: foreground, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      text,
                      style: TextStyle(color: foreground, fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                  ),
                  Icon(Icons.chevron_right, color: foreground, size: 28),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Nagłówek pełnego ekranu — kolor, ikona i słowa mówią, co to za ekran.
class _PageHeader extends StatelessWidget {
  final Color background;
  final Color foreground;
  final IconData icon;
  final String title;
  final String subtitle;
  final String? counter;

  const _PageHeader({
    required this.background,
    required this.foreground,
    required this.icon,
    required this.title,
    required this.subtitle,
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
  final int position;
  final int total;
  final VoidCallback onDefer;

  const _IncomingOrderPage({
    super.key,
    required this.order,
    required this.provider,
    required this.position,
    required this.total,
    required this.onDefer,
  });

  @override
  State<_IncomingOrderPage> createState() => _IncomingOrderPageState();
}

class _IncomingOrderPageState extends State<_IncomingOrderPage> {
  /// Czy pod krawędzią ekranu jest jeszcze treść. Służy WYŁĄCZNIE do
  /// podpowiedzi „przewiń w dół" — o tym, czy wolno potwierdzić, decyduje
  /// układ (przycisk leży pod treścią), nie ten pomiar.
  bool _moreBelow = false;

  // Własny kontroler: nad nawigatorem nie ma PrimaryScrollController, a
  // Scrollbar i lista muszą dzielić ten sam.
  final _scroll = ScrollController();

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
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      child: Column(
        children: [
          _PageHeader(
            background: const Color(0xFFFFC107),
            foreground: Colors.black,
            icon: Icons.assignment_late,
            title: 'ROZKAZ DO POTWIERDZENIA',
            subtitle: '${order.kind.code} nr ${order.number} · pociąg ${order.trainLabel}',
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
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_moreBelow)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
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
                        ),
                      ),
                    OutlinedButton.icon(
                      onPressed: widget.onDefer,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(56),
                        textStyle: Theme.of(context)
                            .textTheme
                            .labelLarge
                            ?.copyWith(fontSize: 17, fontWeight: FontWeight.w600),
                      ),
                      icon: const Icon(Icons.schedule),
                      label: const Text('Odłóż — potwierdzę później'),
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
  final VoidCallback onUnderstood;

  const _RevocationNoticePage({
    super.key,
    required this.order,
    required this.remaining,
    required this.onUnderstood,
  });

  @override
  State<_RevocationNoticePage> createState() => _RevocationNoticePageState();
}

class _RevocationNoticePageState extends State<_RevocationNoticePage> {
  final _scroll = ScrollController();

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
                child: FilledButton.icon(
                  onPressed: widget.onUnderstood,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(64),
                    textStyle: Theme.of(context)
                        .textTheme
                        .labelLarge
                        ?.copyWith(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  icon: const Icon(Icons.check, size: 28),
                  label: const Text('Rozumiem'),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
