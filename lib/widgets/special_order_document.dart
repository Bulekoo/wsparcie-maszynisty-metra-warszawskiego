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
          // Flexible: przy dużej czcionce systemowej na wąskim telefonie napis
          // „Czeka na potwierdzenie" ma się złamać, a nie wyjść poza ekran.
          Flexible(
            child: Text(status.label, style: TextStyle(color: style.color, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

/// Znacznik podglądu — rozkaz dopiero składany w formularzu nie ma stanu,
/// więc nie może nosić znacznika „Czeka na potwierdzenie" jak wydany.
class _DraftChip extends StatelessWidget {
  const _DraftChip();

  @override
  Widget build(BuildContext context) {
    const color = Colors.lightBlueAccent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.edit_note, size: 18, color: color),
          SizedBox(width: 6),
          Flexible(
            child: Text(
              SpecialOrderDocument.draftLabel,
              style: TextStyle(color: color, fontWeight: FontWeight.w600),
            ),
          ),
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

  /// Podgląd rozkazu, który NIE został jeszcze wydany (formularz wydającego):
  /// zamiast stanu pokazuje znacznik [draftLabel], a linia „Otrzymał" nie
  /// twierdzi, że rozkaz czeka na potwierdzenie — maszynista go jeszcze nie
  /// ma. Sama treść (nagłówek i punkty) jest identyczna z tą po wydaniu.
  final bool draft;

  static const draftLabel = 'Podgląd — niewydany';

  const SpecialOrderDocument(this.order, {super.key, this.textScale = 1, this.draft = false});

  @override
  Widget build(BuildContext context) {
    final lines = [
      for (final line in specialOrderLines(order))
        draft && line.startsWith('Otrzymał:')
            ? 'Otrzymał: ${order.recipientName.isEmpty ? '…' : order.recipientName} — rozkaz jeszcze niewydany'
            : line,
    ];
    final base = Theme.of(context).textTheme.bodyLarge ?? const TextStyle(fontSize: 16);
    final body = base.copyWith(fontSize: (base.fontSize ?? 16) * textScale, height: 1.35);
    final revoked = order.status == SpecialOrderStatus.revoked;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Wrap, nie Row: na telefonie (zwłaszcza przy powiększonym tekście
            // na ekranie potwierdzenia) znacznik stanu zabierał większość
            // szerokości i tytuł „ROZKAZ SZCZEGÓLNY „S" nr 7" łamał się w pół
            // słowa na kilka wąskich linii. Teraz znacznik stoi obok tytułu
            // tylko wtedy, gdy się mieści; inaczej schodzi pod tytuł.
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  Text(lines.first, style: body.copyWith(fontWeight: FontWeight.bold, fontSize: body.fontSize! * 1.1)),
                  if (draft) const _DraftChip() else SpecialOrderStatusChip(order.status),
                ],
              ),
            ),
            const SizedBox(height: 6),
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
