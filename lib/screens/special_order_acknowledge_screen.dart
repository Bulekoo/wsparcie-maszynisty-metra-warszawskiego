import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/special_order.dart';
import '../models/special_order_template.dart';
import '../providers/special_order_provider.dart';
import '../widgets/special_order_document.dart';

/// „Rozkaz S nr 7" — krótka nazwa rozkazu w paskach, nagłówkach i
/// powiadomieniach (pełna treść zawsze przez SpecialOrderDocument).
String specialOrderShortTitle(SpecialOrder order) => 'Rozkaz ${order.kind.code} nr ${order.number}';

/// Godzina GG:MM, jak w podpisach rozkazu.
String specialOrderClock(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Data DD.MM.RRRR — do „Wydany …" w nagłówkach.
String specialOrderDate(DateTime t) =>
    '${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')}.${t.year.toString().padLeft(4, '0')}';

/// Data DD.MM — do wąskich pasków („rozkaz S nr 7 z 27.11").
String specialOrderShortDate(DateTime t) =>
    '${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')}';

/// „Wydany 29.11.2026, godz. 14:05" — na każdym pełnym ekranie rozkazu i w
/// nagłówku ekranu rozkazu. Zawsze z DATĄ: sama godzina sprawia, że rozkaz
/// z wczoraj wygląda jak podyktowany przed chwilą.
String specialOrderIssuedLabel(SpecialOrder order) =>
    'Wydany ${specialOrderDate(order.issuedAt)}, godz. ${specialOrderClock(order.issuedAt)}';

/// „Odwołał: Nowak, godz. 15:00" — wspólne dla ekranu rozkazu i bramki.
String specialOrderRevokedByLabel(SpecialOrder order) {
  final at = order.revokedAt;
  return 'Odwołał: ${order.revokedByName}${at == null ? '' : ', godz. ${specialOrderClock(at)}'}';
}

/// Provider podany parametrem (testy, bramka) albo ten z drzewa. Bez
/// nasłuchu — ekrany przebudowują się przez ListenableBuilder, żeby działało
/// to tak samo w obu przypadkach.
SpecialOrderProvider resolveSpecialOrderProvider(BuildContext context, SpecialOrderProvider? injected) =>
    injected ?? Provider.of<SpecialOrderProvider>(context, listen: false);

/// Jeden rozkaz u maszynisty: pełny dokument i — zależnie od stanu —
/// potwierdzenie odbioru, „Otrzymał …" albo informacja o odwołaniu.
class SpecialOrderAcknowledgeScreen extends StatelessWidget {
  final String orderId;

  /// Do testów; w aplikacji provider przychodzi z drzewa.
  final SpecialOrderProvider? provider;

  const SpecialOrderAcknowledgeScreen({super.key, required this.orderId, this.provider});

  @override
  Widget build(BuildContext context) {
    final provider = resolveSpecialOrderProvider(context, this.provider);
    return ListenableBuilder(
      listenable: provider,
      builder: (context, _) {
        final order = provider.byId(orderId);
        return Scaffold(
          appBar: AppBar(title: Text(order == null ? 'Rozkaz szczególny' : specialOrderShortTitle(order))),
          body: SafeArea(
            child: order == null
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Tego rozkazu nie ma już na liście.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 16),
                      ),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _IssuedHeader(order),
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(12),
                          child: SpecialOrderAcknowledgePanel(
                            order: order,
                            provider: provider,
                            // Rozkaz do potwierdzenia czyta się i porównuje z
                            // radiem — większy; rozkaz do wglądu może być
                            // zwykły.
                            textScale: order.awaitsAcknowledgement ? 1.25 : 1.1,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

/// Stały pasek pod tytułem ekranu: kiedy rozkaz wydano (data i godzina).
class _IssuedHeader extends StatelessWidget {
  final SpecialOrder order;

  const _IssuedHeader(this.order);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Icon(Icons.event, size: 24, color: scheme.onSurface),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                specialOrderIssuedLabel(order),
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: scheme.onSurface),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Treść rozkazu z akcją właściwą dla jego stanu — ten sam widget w bramce
/// (pełny ekran nad aplikacją) i na ekranie z listy, żeby potwierdzanie
/// wyglądało i działało wszędzie tak samo.
///
/// Potwierdzenie ma być świadome, ale możliwe jedną ręką. Wybrane
/// zabezpieczenie: pole „Treść zgodna z podyktowaną przez radio", a pole i
/// przycisk leżą POD treścią rozkazu (widget nie przewija się sam — przewija
/// go ekran, który go osadza).
///  - Pole nazywa to, co maszynista poświadcza (porównał z radiem), i wymaga
///    drugiego, osobnego dotknięcia także przy krótkim rozkazie — a rozkazy
///    są zwykle krótkie i mieszczą się na ekranie, więc warunek „przewiń do
///    końca" byłby wtedy spełniony od razu i niczego by nie chronił.
///  - Umieszczenie pod treścią daje „doczytaj do końca" przy długim rozkazie
///    samym układem, bez śledzenia pozycji przewijania, które przy zmianie
///    skali tekstu czy obrocie ekranu potrafi zostawić przycisk na stałe
///    nieaktywny — a w kabinie zablokowane potwierdzenie to też błąd.
class SpecialOrderAcknowledgePanel extends StatefulWidget {
  final SpecialOrder order;
  final SpecialOrderProvider provider;
  final double textScale;

  /// Wołane raz, gdy serwer przyjął potwierdzenie.
  final VoidCallback? onAcknowledged;

  const SpecialOrderAcknowledgePanel({
    super.key,
    required this.order,
    required this.provider,
    this.textScale = 1.25,
    this.onAcknowledged,
  });

  @override
  State<SpecialOrderAcknowledgePanel> createState() => _SpecialOrderAcknowledgePanelState();
}

class _SpecialOrderAcknowledgePanelState extends State<SpecialOrderAcknowledgePanel> {
  bool _contentMatches = false;

  @override
  void didUpdateWidget(SpecialOrderAcknowledgePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Zaznaczenie dotyczy jednej, konkretnej treści — nie może przejść na
    // następny rozkaz w kolejce.
    if (oldWidget.order.id != widget.order.id) _contentMatches = false;
  }

  Future<void> _confirm() async {
    final accepted = await widget.provider.acknowledge(widget.order);
    if (accepted && mounted) widget.onAcknowledged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    return ListenableBuilder(
      listenable: widget.provider,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Odwołanie NAD treścią: kto otwiera odwołany rozkaz, ma najpierw
          // przeczytać, że nie obowiązuje.
          if (order.status == SpecialOrderStatus.revoked) ...[
            _RevokedInfo(order),
            const SizedBox(height: 8),
          ],
          // Zaległy: zanim maszynista przeczyta treść, ma wiedzieć, że to nie
          // jest rozkaz podyktowany przed chwilą.
          if (widget.provider.isStale(order)) ...[
            _InfoBox(
              color: Colors.deepOrange,
              icon: Icons.history,
              title: 'ROZKAZ ZALEGŁY — niepotwierdzony od ponad ${kSpecialOrderStaleAfter.inHours} godzin',
              lines: ['${specialOrderIssuedLabel(order)}. Zgłoś dyspozytorowi.'],
            ),
            const SizedBox(height: 8),
          ],
          SpecialOrderDocument(order, textScale: widget.textScale),
          const SizedBox(height: 12),
          if (order.status == SpecialOrderStatus.issued) ..._confirmation(context, order),
          if (order.status == SpecialOrderStatus.acknowledged) _AcknowledgedInfo(order),
        ],
      ),
    );
  }

  List<Widget> _confirmation(BuildContext context, SpecialOrder order) {
    final scheme = Theme.of(context).colorScheme;
    final inFlight = widget.provider.isAcknowledging(order.id);
    final error = widget.provider.acknowledgeErrorFor(order.id);
    return [
      Material(
        color: scheme.surfaceContainerHighest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: _contentMatches ? scheme.primary : scheme.outline, width: 2),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Center(
            child: CheckboxListTile(
              value: _contentMatches,
              onChanged: inFlight ? null : (v) => setState(() => _contentMatches = v ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text(
                'Treść zgodna z podyktowaną przez radio',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      if (error != null) ...[
        _InfoBox(
          color: scheme.error,
          icon: Icons.error_outline,
          title: 'Rozkaz NIE jest potwierdzony',
          lines: [error],
        ),
        const SizedBox(height: 12),
      ],
      FilledButton.icon(
        onPressed: _contentMatches && !inFlight ? _confirm : null,
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(64),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          // copyWith na stylu z motywu, żeby nie zgubić kroju pisma aplikacji.
          textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        icon: inFlight
            ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3))
            : Icon(error == null ? Icons.check_circle : Icons.refresh, size: 28),
        label: Text(
          inFlight
              ? 'Zapisuję potwierdzenie…'
              : error == null
                  ? 'Potwierdzam treść i odbiór rozkazu'
                  : 'Spróbuj ponownie',
          textAlign: TextAlign.center,
        ),
      ),
      if (!_contentMatches) ...[
        const SizedBox(height: 8),
        Text(
          'Najpierw zaznacz, że treść zgadza się z podyktowaną przez radio.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 16, color: scheme.onSurfaceVariant),
        ),
      ],
    ];
  }
}

class _AcknowledgedInfo extends StatelessWidget {
  final SpecialOrder order;

  const _AcknowledgedInfo(this.order);

  @override
  Widget build(BuildContext context) {
    final at = order.acknowledgedAt;
    return _InfoBox(
      color: specialOrderStatusStyle(SpecialOrderStatus.acknowledged).color,
      icon: Icons.check_circle,
      title: 'Otrzymał: ${order.acknowledgedByName}${at == null ? '' : ', godz. ${specialOrderClock(at)}'}',
      lines: const ['Treść i odbiór rozkazu potwierdzone.'],
    );
  }
}

class _RevokedInfo extends StatelessWidget {
  final SpecialOrder order;

  const _RevokedInfo(this.order);

  @override
  Widget build(BuildContext context) {
    return _InfoBox(
      color: Colors.redAccent,
      icon: Icons.block,
      title: 'ROZKAZ ODWOŁANY — nie obowiązuje',
      lines: [
        specialOrderRevokedByLabel(order),
        if (order.revokeReason.isNotEmpty) 'Powód: ${order.revokeReason}',
      ],
    );
  }
}

/// Ramka z ikoną i słowami — stan nigdy samym kolorem.
class _InfoBox extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String title;
  final List<String> lines;

  const _InfoBox({required this.color, required this.icon, required this.title, this.lines = const []});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color, width: 2),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                for (final line in lines)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(line, style: const TextStyle(fontSize: 16)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
