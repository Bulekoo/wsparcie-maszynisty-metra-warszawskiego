import 'package:flutter/material.dart';

import '../models/special_order.dart';

/// Kolor i ikona stanu rozkazu — jedno miejsce dla tablicy wydającego, listy
/// maszynisty i samego dokumentu. Stan nigdy nie jest sygnalizowany samym
/// kolorem: zawsze idzie z ikoną i słowem (patrz [SpecialOrderStatusChip]).
({Color color, IconData icon}) specialOrderStatusStyle(SpecialOrderStatus status) => switch (status) {
      SpecialOrderStatus.issued => (color: Colors.amber, icon: Icons.hourglass_top),
      SpecialOrderStatus.acknowledged => (color: Colors.green, icon: Icons.check_circle),
      SpecialOrderStatus.revoked => (color: Colors.grey, icon: Icons.block),
    };

class SpecialOrderStatusChip extends StatelessWidget {
  final SpecialOrderStatus status;

  const SpecialOrderStatusChip(this.status, {super.key});

  @override
  Widget build(BuildContext context) {
    final style = specialOrderStatusStyle(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: style.color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: style.color.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(style.icon, size: 16, color: style.color),
          const SizedBox(width: 6),
          Text(status.label, style: TextStyle(color: style.color, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

/// Rozkaz szczególny w układzie papierowego wzoru — ten sam tekst
/// ([specialOrderLines]) widzi wydający przed wydaniem, maszynista przy
/// potwierdzaniu i obie strony później. Celowo zwykły, duży tekst bez
/// skrótów: to dokument, który czyta się w kabinie i porównuje z tym, co
/// padło przez radio.
class SpecialOrderDocument extends StatelessWidget {
  final SpecialOrder order;

  /// Skala tekstu — ekran potwierdzenia u maszynisty używa większej.
  final double textScale;

  const SpecialOrderDocument(this.order, {super.key, this.textScale = 1});

  @override
  Widget build(BuildContext context) {
    final lines = specialOrderLines(order);
    final base = Theme.of(context).textTheme.bodyLarge ?? const TextStyle(fontSize: 16);
    final body = base.copyWith(fontSize: (base.fontSize ?? 16) * textScale, height: 1.35);
    final revoked = order.status == SpecialOrderStatus.revoked;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(lines.first, style: body.copyWith(fontWeight: FontWeight.bold, fontSize: body.fontSize! * 1.1)),
                ),
                const SizedBox(width: 12),
                SpecialOrderStatusChip(order.status),
              ],
            ),
            const SizedBox(height: 4),
            for (final line in lines.skip(1))
              if (line.isEmpty)
                const SizedBox(height: 10)
              else
                Text(
                  line,
                  style: _styleFor(line, body, revoked),
                ),
          ],
        ),
      ),
    );
  }

  TextStyle _styleFor(String line, TextStyle body, bool revoked) {
    if (line.startsWith('ODWOŁANY')) return body.copyWith(fontWeight: FontWeight.bold, color: Colors.redAccent);
    // Tytuły działów („1. Zezwalam:") — nie zaczynają się od wcięcia.
    final isSectionTitle = RegExp(r'^\d+\.').hasMatch(line);
    final style = isSectionTitle ? body.copyWith(fontWeight: FontWeight.w600) : body;
    // Treść odwołanego rozkazu zostaje czytelna, ale wyraźnie nieobowiązująca.
    final isClause = line.startsWith('  ');
    return revoked && (isClause || isSectionTitle) ? style.copyWith(decoration: TextDecoration.lineThrough) : style;
  }
}
