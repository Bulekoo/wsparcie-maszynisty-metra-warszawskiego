import 'package:flutter/material.dart';

import '../../models/special_order_template.dart';
import 'order_field_input.dart';
import 'special_order_draft.dart';

/// Klucze pól formularza — stabilne, żeby pole tekstowe nie gubiło wpisanej
/// wartości przy przebudowie ekranu (i żeby testy mogły je wskazać).
Key orderClauseKey(String clauseId) => ValueKey('clause-$clauseId');
Key orderFieldKey(String clauseId, String fieldKey) => ValueKey('field-$clauseId-$fieldKey');
Key orderCellKey(String clauseId, int rowId, String fieldKey) => ValueKey('cell-$clauseId-$rowId-$fieldKey');
Key orderAddRowKey(String clauseId) => ValueKey('add-row-$clauseId');
Key orderRemoveRowKey(String clauseId, int rowId) => ValueKey('remove-row-$clauseId-$rowId');

/// Treść rozkazu do zaznaczenia: działy i punkty WPROST ze wzoru bieżącego
/// rodzaju. Ten widget nie zna żadnego brzmienia — iteruje po
/// `template.sections`, więc zmiana wzoru zmienia formularz bez dotykania
/// ekranu, a formularz nie może rozjechać się z tym, co zobaczy maszynista.
class OrderClauseEditor extends StatelessWidget {
  final SpecialOrderDraft draft;

  /// Wołane po każdej zmianie stanu [draft] — ekran przebudowuje podgląd.
  final VoidCallback onChanged;

  /// Po nieudanej próbie wydania: braki widać przy polach i przy punktach.
  final bool showErrors;
  final bool enabled;

  const OrderClauseEditor({
    super.key,
    required this.draft,
    required this.onChanged,
    this.showErrors = false,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final template = draft.template;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final section in template.sections) ...[
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Text(
              section.title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
          for (final clause in section.clauses) _clauseCard(context, clause),
        ],
      ],
    );
  }

  Widget _clauseCard(BuildContext context, OrderClauseTemplate clause) {
    final selected = draft.isSelected(clause.id);
    final scheme = Theme.of(context).colorScheme;
    final missing = selected && showErrors ? draft.missingIn(clause) : const <String>[];
    final invalid = selected && showErrors ? draft.invalidIn(clause) : const <String>[];
    final hasInputs = clause.fields.isNotEmpty || clause.table != null;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      // Zaznaczony punkt wyróżnia ramka i ptaszek w polu wyboru — nie sam
      // kolor tła.
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: missing.isNotEmpty || invalid.isNotEmpty
              ? scheme.error
              : (selected ? scheme.primary : Colors.transparent),
          width: 2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CheckboxListTile(
            key: orderClauseKey(clause.id),
            value: selected,
            enabled: enabled,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(orderClauseFormLabel(clause), style: const TextStyle(fontSize: 16, height: 1.3)),
            onChanged: (value) {
              draft.setSelected(clause.id, value ?? false);
              onChanged();
            },
          ),
          if (selected && hasInputs)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (clause.fields.isNotEmpty) _fields(clause),
                  if (clause.table != null) _table(context, clause, clause.table!),
                  if (missing.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.error_outline, size: 20, color: scheme.error),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Brakuje: ${missing.join(', ')}',
                              style: TextStyle(fontSize: 16, color: scheme.error),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (invalid.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.error_outline, size: 20, color: scheme.error),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Godzina w formacie GG:MM: ${invalid.join(', ')}',
                              style: TextStyle(fontSize: 16, color: scheme.error),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Godzina, której nie da się odczytać jako GG:MM — tym samym parserem,
  /// którym formularz ją potem zapisze (patrz SpecialOrderDraft.invalidIn).
  static String? _formatError(OrderField field, String value) =>
      field.type == OrderFieldType.time && value.trim().isNotEmpty && normalizeOrderTime(value) == null
          ? 'Godzina w formacie GG:MM'
          : null;

  /// Pola punktu obok siebie, gdy się mieszczą; dłuższy tekst własnymi
  /// słowami zajmuje całą szerokość.
  Widget _fields(OrderClauseTemplate clause) => Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          for (final field in clause.fields)
            SizedBox(
              width: field.type == OrderFieldType.text ? double.infinity : 220,
              child: OrderFieldTextField(
                key: orderFieldKey(clause.id, field.key),
                field: field,
                value: draft.valueOf(clause.id, field.key),
                showMissing: showErrors,
                formatError: _formatError(field, draft.valueOf(clause.id, field.key)),
                enabled: enabled,
                onChanged: (value) {
                  draft.setValue(clause.id, field.key, value);
                  onChanged();
                },
              ),
            ),
        ],
      );

  Widget _table(BuildContext context, OrderClauseTemplate clause, OrderTable table) {
    final rows = draft.rowsOf(clause.id);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, row) in rows.indexed)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 12),
            decoration: BoxDecoration(
              border: Border.all(color: scheme.outlineVariant),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Wiersz ${index + 1}',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                    // IconButton ma domyślnie cel dotyku 48 px.
                    IconButton(
                      key: orderRemoveRowKey(clause.id, row.id),
                      tooltip: 'Usuń wiersz ${index + 1}',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: enabled
                          ? () {
                              draft.removeRow(clause.id, row.id);
                              onChanged();
                            }
                          : null,
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      for (final column in table.columns)
                        SizedBox(
                          width: column.type == OrderFieldType.text ? double.infinity : 160,
                          child: OrderFieldTextField(
                            key: orderCellKey(clause.id, row.id, column.key),
                            field: column,
                            value: row.values[column.key] ?? '',
                            showMissing: showErrors,
                            formatError: _formatError(column, row.values[column.key] ?? ''),
                            enabled: enabled,
                            onChanged: (value) {
                              draft.setCell(clause.id, row.id, column.key, value);
                              onChanged();
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: orderAddRowKey(clause.id),
            style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: enabled
                ? () {
                    draft.addRow(clause.id);
                    onChanged();
                  }
                : null,
            icon: const Icon(Icons.add),
            label: const Text('Dodaj wiersz', style: TextStyle(fontSize: 16)),
          ),
        ),
      ],
    );
  }
}
