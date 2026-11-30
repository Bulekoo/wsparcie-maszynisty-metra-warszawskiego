import 'package:flutter/material.dart';

import '../models/special_order.dart';
import '../providers/special_order_provider.dart';
import '../widgets/special_order_document.dart';
import 'special_order_acknowledge_screen.dart';

/// Dzień, pod którym rozkaz stoi w historii: „dnia" z nagłówka rozkazu
/// (a gdyby go brakło — dzień wydania).
String specialOrderDayKey(SpecialOrder order) =>
    order.orderDate.isNotEmpty ? order.orderDate : SpecialOrder.dateKey(order.issuedAt);

/// Historia pogrupowana dniami: najnowszy dzień pierwszy, w dniu najnowszy
/// rozkaz pierwszy. Czekające na potwierdzenie NIE wchodzą do historii —
/// mają własną sekcję na górze. Czysta funkcja, do testów.
List<({String dayKey, List<SpecialOrder> orders})> groupSpecialOrderHistory(Iterable<SpecialOrder> orders) {
  final byDay = <String, List<SpecialOrder>>{};
  for (final o in orders) {
    if (o.awaitsAcknowledgement) continue;
    byDay.putIfAbsent(specialOrderDayKey(o), () => []).add(o);
  }
  final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final day in days)
      (dayKey: day, orders: byDay[day]!..sort((a, b) => b.issuedAt.compareTo(a.issuedAt))),
  ];
}

String _dayLabel(String dayKey, String todayKey) {
  final parts = dayKey.split('-');
  final date = parts.length == 3 ? '${parts[2]}.${parts[1]}.${parts[0]}' : dayKey;
  return dayKey == todayKey ? 'Dzisiaj · $date' : date;
}

/// „Rozkazy szczególne" maszynisty: czekające na potwierdzenie na górze,
/// niżej historia dniami. Rozkaz zostaje tu do wglądu po potwierdzeniu i po
/// odwołaniu.
class MySpecialOrdersScreen extends StatelessWidget {
  /// Do testów; w aplikacji provider przychodzi z drzewa.
  final SpecialOrderProvider? provider;

  /// Zegar — do ustalenia, który dzień historii jest „dzisiaj".
  final DateTime Function()? now;

  const MySpecialOrdersScreen({super.key, this.provider, this.now});

  @override
  Widget build(BuildContext context) {
    final provider = resolveSpecialOrderProvider(context, this.provider);
    return Scaffold(
      appBar: AppBar(title: const Text('Rozkazy szczególne')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: provider,
          builder: (context, _) => _body(context, provider),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, SpecialOrderProvider provider) {
    final orders = provider.orders;
    final streamError = provider.streamError;
    if (orders.isEmpty) {
      // Kolejność ma znaczenie: „Nie masz rozkazów" wolno powiedzieć dopiero,
      // gdy pustą listę potwierdził SERWER. Pusta lista z pamięci urządzenia
      // (brak sieci, pierwsze pobranie) znaczy tylko „nie wiem".
      if (provider.offline) {
        return const _CenteredMessage(
          leading: Icon(Icons.wifi_off, size: 64),
          text: 'Brak połączenia — nie udało się sprawdzić na serwerze, czy masz rozkazy szczególne.',
        );
      }
      if (provider.loading) {
        return const _CenteredMessage(
          leading: CircularProgressIndicator(),
          text: 'Wczytuję rozkazy…',
        );
      }
      if (streamError != null) {
        return _CenteredMessage(
          leading: const Icon(Icons.cloud_off, size: 64),
          text: streamError,
          action: FilledButton.icon(
            onPressed: provider.retry,
            style: FilledButton.styleFrom(minimumSize: const Size(0, 56)),
            icon: const Icon(Icons.refresh),
            label: const Text('Spróbuj ponownie'),
          ),
        );
      }
      if (provider.fromCache) {
        return const _CenteredMessage(
          leading: CircularProgressIndicator(),
          text: 'Sprawdzam rozkazy na serwerze…',
        );
      }
      return const _CenteredMessage(
        leading: Icon(Icons.assignment_turned_in_outlined, size: 64),
        text: 'Nie masz rozkazów szczególnych',
      );
    }

    final stale = provider.stalePending;
    final pending = provider.freshPending;
    final history = groupSpecialOrderHistory(orders);
    final today = (now ?? DateTime.now)();
    final todayKey = SpecialOrder.dateKey(today);
    void open(SpecialOrder order) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SpecialOrderAcknowledgeScreen(orderId: order.id, provider: this.provider),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (streamError != null)
          _ListWarning(
            icon: Icons.cloud_off,
            message: '$streamError Lista może być nieaktualna.',
            onRetry: provider.retry,
          )
        else if (provider.offline)
          // Bez „Ponów": Firestore sam wznawia połączenie.
          const _ListWarning(icon: Icons.wifi_off, message: 'Brak połączenia — lista może być nieaktualna.'),
        // Zaległe NAD wszystkim: to one wymagają wyjaśnienia z dyspozytorem.
        if (stale.isNotEmpty) ...[
          _SectionHeader(
            icon: Icons.history,
            color: _staleColor,
            text: 'Zaległe — niepotwierdzone (${stale.length})',
          ),
          for (final o in stale)
            _OrderRow(key: ValueKey('stale-${o.id}'), order: o, today: today, stale: true, onTap: () => open(o)),
          const SizedBox(height: 12),
        ],
        if (pending.isNotEmpty) ...[
          _SectionHeader(
            icon: Icons.assignment_late,
            color: specialOrderStatusStyle(SpecialOrderStatus.issued).color,
            text: 'Czekają na potwierdzenie (${pending.length})',
          ),
          for (final o in pending)
            _OrderRow(key: ValueKey('pending-${o.id}'), order: o, today: today, highlighted: true, onTap: () => open(o)),
          const SizedBox(height: 12),
        ],
        if (history.isNotEmpty) const _SectionHeader(icon: Icons.history, text: 'Historia'),
        for (final day in history)
          Card(
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              // Klucz po dniu: stan rozwinięcia zostaje przy swoim dniu, gdy
              // nad nim pojawi się nowy.
              key: PageStorageKey<String>('special-orders-day-${day.dayKey}'),
              initiallyExpanded: day.dayKey == todayKey,
              title: Text(
                _dayLabel(day.dayKey, todayKey),
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
              ),
              subtitle: Text('Rozkazów: ${day.orders.length}', style: const TextStyle(fontSize: 16)),
              childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              children: [
                for (final o in day.orders) _OrderRow(key: ValueKey('history-${o.id}'), order: o, onTap: () => open(o)),
              ],
            ),
          ),
      ],
    );
  }
}

class _CenteredMessage extends StatelessWidget {
  final Widget leading;
  final String text;
  final Widget? action;

  const _CenteredMessage({required this.leading, required this.text, this.action});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            leading,
            const SizedBox(height: 16),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 17)),
            if (action != null) ...[const SizedBox(height: 24), action!],
          ],
        ),
      ),
    );
  }
}

/// Kolor wyróżnienia zaległych rozkazów (zawsze obok ikony i słowa).
const _staleColor = Colors.deepOrange;

/// Lista jest, ale nie wiadomo, czy aktualna: nasłuch zerwany (z „Ponów")
/// albo brak połączenia (bez akcji — połączenie wraca samo).
class _ListWarning extends StatelessWidget {
  final IconData icon;
  final String message;
  final VoidCallback? onRetry;

  const _ListWarning({required this.icon, required this.message, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(icon, color: scheme.onErrorContainer, size: 28),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message,
                style: TextStyle(fontSize: 16, color: scheme.onErrorContainer),
              ),
            ),
            if (onRetry != null) ...[
              const SizedBox(width: 8),
              FilledButton(
                onPressed: onRetry,
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                child: const Text('Ponów'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color? color;

  const _SectionHeader({required this.icon, required this.text, this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
      child: Row(
        children: [
          Icon(icon, color: color, size: 24),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
        ],
      ),
    );
  }
}

class _OrderRow extends StatelessWidget {
  final SpecialOrder order;
  final bool highlighted;

  /// Zaległy niepotwierdzony rozkaz — osobne wyróżnienie i dopisek.
  final bool stale;

  /// Gdy podane, rozkaz wydany innego dnia pokazuje też DATĘ wydania —
  /// sama godzina sprawia, że wczorajszy rozkaz wygląda jak dzisiejszy.
  /// (Historia jest pogrupowana dniami, więc tam data jest w nagłówku.)
  final DateTime? today;
  final VoidCallback onTap;

  const _OrderRow({
    super.key,
    required this.order,
    required this.onTap,
    this.highlighted = false,
    this.stale = false,
    this.today,
  });

  @override
  Widget build(BuildContext context) {
    final revoked = order.status == SpecialOrderStatus.revoked;
    final accent = stale ? _staleColor : specialOrderStatusStyle(SpecialOrderStatus.issued).color;
    final today = this.today;
    final otherDay = today != null && SpecialOrder.dateKey(order.issuedAt) != SpecialOrder.dateKey(today);
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: highlighted || stale ? BorderSide(color: accent, width: stale ? 3 : 2) : BorderSide.none,
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      specialOrderShortTitle(order),
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        // Odwołany nie obowiązuje — widać to już na liście
                        // (obok słowa „Odwołany" w znaczniku stanu).
                        decoration: revoked ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text('Pociąg ${order.trainLabel}', style: const TextStyle(fontSize: 16)),
                    Text(
                      'Wydał: ${order.issuedByName}, '
                      '${otherDay ? '${specialOrderDate(order.issuedAt)}, ' : ''}'
                      'godz. ${specialOrderClock(order.issuedAt)}',
                      style: const TextStyle(fontSize: 16),
                    ),
                    if (stale) ...[
                      const SizedBox(height: 6),
                      const Row(
                        children: [
                          Icon(Icons.history, color: _staleColor, size: 24),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Zaległy — zgłoś dyspozytorowi',
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 8),
                    SpecialOrderStatusChip(order.status),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, size: 28),
            ],
          ),
        ),
      ),
    );
  }
}
