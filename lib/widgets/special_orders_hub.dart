import 'package:flutter/material.dart';

import '../providers/special_order_provider.dart';
import '../screens/my_special_orders_screen.dart';
import '../screens/special_order_issue_screen.dart';
import '../screens/special_orders_board_screen.dart';

/// Zakładka „Rozkazy szczególne" w „Ograniczeniach na linii": wejście do
/// własnych rozkazów (maszynista) i do tablicy wydającego (dyspozytor).
///
/// Uprawnienia przychodzą parametrami, a nie z AuthProvider — ekran, który
/// tę zakładkę pokazuje, i tak je zna, a widget daje się dzięki temu
/// postawić w teście bez Firebase.
class SpecialOrdersHub extends StatelessWidget {
  /// Konto może wydawać rozkazy (Capability.issueSpecialOrders).
  final bool canIssue;

  /// Konto prowadzi pociągi (Capability.drive) — rozkazy są do niego
  /// adresowane.
  final bool canDrive;

  /// Rozkazy zalogowanego; null, gdy nasłuch nie jest podpięty (np. w
  /// teście innego ekranu) — wtedy część „moje rozkazy" się nie pokazuje.
  final SpecialOrderProvider? orders;

  const SpecialOrdersHub({
    super.key,
    required this.canIssue,
    required this.canDrive,
    required this.orders,
  });

  void _open(BuildContext context, Widget screen) =>
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    final orders = this.orders;
    final pending = orders?.pending.length ?? 0;
    // Rozkaz jest adresowany do osoby: konto bez uprawnienia jazdy, które
    // mimo to dostało rozkaz, też musi mieć do niego dojście.
    final showMine = orders != null && (canDrive || orders.orders.isNotEmpty);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Rozkaz szczególny „S" lub „O" wydający dyktuje przez radio i wydaje w aplikacji. '
          'Maszynista potwierdza w aplikacji treść i odbiór, a rozkaz zostaje u obu stron do wglądu.',
          style: TextStyle(fontSize: 16, height: 1.35),
        ),
        const SizedBox(height: 16),
        if (showMine)
          _HubCard(
            key: const ValueKey('special-orders-hub-mine'),
            // Stan słowem i ikoną, nie samym kolorem.
            icon: pending > 0
                ? Icons.assignment_late
                : Icons.assignment_turned_in,
            color: pending > 0 ? Colors.amber : Colors.green,
            title: 'Moje rozkazy szczególne',
            subtitle: pending > 0
                ? 'Czeka na potwierdzenie: $pending'
                : 'Nic nie czeka na potwierdzenie',
            onTap: () => _open(context, const MySpecialOrdersScreen()),
          ),
        if (canIssue) ...[
          _HubCard(
            key: const ValueKey('special-orders-hub-board'),
            icon: Icons.fact_check,
            color: Colors.lightBlueAccent,
            title: 'Tablica wydającego',
            subtitle:
                'Wydane rozkazy, potwierdzenia odbioru, odwołanie rozkazu',
            onTap: () => _open(context, const SpecialOrdersBoardScreen()),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 56,
            child: FilledButton.icon(
              key: const ValueKey('special-orders-hub-issue'),
              onPressed: () => _open(context, const SpecialOrderIssueScreen()),
              icon: const Icon(Icons.add),
              label: const Text(
                'Wydaj rozkaz szczególny',
                style: TextStyle(fontSize: 16),
              ),
            ),
          ),
        ],
        if (!showMine && !canIssue)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Na tym koncie nie ma rozkazów szczególnych. Rozkazy wydaje dyspozytor '
              '(albo dyżurny stacji) maszyniście prowadzącemu pociąg.',
              style: TextStyle(fontSize: 16, height: 1.35),
            ),
          ),
      ],
    );
  }
}

class _HubCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _HubCard({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: color.withValues(alpha: 0.12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: color.withValues(alpha: 0.5)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 72),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Icon(icon, size: 36, color: color),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(subtitle, style: const TextStyle(fontSize: 16)),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right, size: 28),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
