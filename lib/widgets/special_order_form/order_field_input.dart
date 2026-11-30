import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/special_order_template.dart';

/// Zamienia wpisywany tekst na wielkie litery już w polu — żeby wydający
/// widział oznaczenie (KY22, B1) dokładnie tak, jak trafi do rozkazu, a nie
/// dowiadywał się o zamianie dopiero z podglądu.
class UpperCaseTextFormatter extends TextInputFormatter {
  const UpperCaseTextFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) =>
      newValue.copyWith(text: newValue.text.toUpperCase());
}

/// Jak wpisuje się pole danego rodzaju: klawiatura, wielkie litery,
/// dozwolone znaki.
class OrderFieldInput {
  final TextInputType keyboard;
  final TextCapitalization capitalization;
  final List<TextInputFormatter> formatters;

  /// Dłuższy tekst własnymi słowami — pole rośnie w dół zamiast przewijać
  /// się w jednej linii, bo wydający musi widzieć całość tego, co podyktował.
  final bool multiline;

  const OrderFieldInput({
    required this.keyboard,
    this.capitalization = TextCapitalization.none,
    this.formatters = const [],
    this.multiline = false,
  });

  bool get upperCase => capitalization == TextCapitalization.characters;
}

OrderFieldInput orderFieldInputFor(OrderFieldType type) {
  // O wielkich literach decyduje jądro (normalizeOrderFieldValue), nie druga
  // lista typów tutaj — pole ma pokazywać to samo, co zostanie zapisane.
  final upper = normalizeOrderFieldValue(type, 'a') == 'A';
  return switch (type) {
    // Tylko cyfry: klawiatura numeryczna i odrzucanie reszty.
    OrderFieldType.minutes || OrderFieldType.speed => OrderFieldInput(
        keyboard: TextInputType.number,
        formatters: [FilteringTextInputFormatter.digitsOnly],
      ),
    OrderFieldType.time => OrderFieldInput(
        keyboard: TextInputType.datetime,
        formatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9:.]'))],
      ),
    OrderFieldType.text => const OrderFieldInput(keyboard: TextInputType.multiline, multiline: true),
    // Oznaczenia (semafor, tor, stacja, szlak, km lub stacja, pociąg): litery
    // i cyfry razem, np. KY22, B1, 3T, „km 3,2" — dlatego zwykła klawiatura,
    // a nie numeryczna, która nie pozwoliłaby wpisać litery ani przecinka.
    _ => OrderFieldInput(
        keyboard: TextInputType.text,
        capitalization: upper ? TextCapitalization.characters : TextCapitalization.none,
        formatters: upper ? const [UpperCaseTextFormatter()] : const [],
      ),
  };
}

/// Jedno pole punktu rozkazu. [value] to bieżąca wartość ze stanu formularza
/// (pole bywa odtwarzane po zwinięciu i rozwinięciu punktu, więc samo jej
/// nie przechowuje), a każda zmiana wraca przez [onChanged].
class OrderFieldTextField extends StatelessWidget {
  final OrderField field;
  final String value;
  final ValueChanged<String> onChanged;

  /// Pokaż „Uzupełnij" przy pustym polu — dopiero po próbie wydania, żeby
  /// formularz nie świecił błędami, zanim ktokolwiek zaczął pisać.
  final bool showMissing;
  final bool enabled;

  /// Komunikat o niepoprawnym formacie wpisu (np. godzina „25:99") — podaje
  /// formularz, bo to on wie, jak pole zostanie odczytane. `null` = poprawne.
  final String? formatError;

  const OrderFieldTextField({
    super.key,
    required this.field,
    required this.value,
    required this.onChanged,
    this.showMissing = false,
    this.enabled = true,
    this.formatError,
  });

  @override
  Widget build(BuildContext context) {
    final input = orderFieldInputFor(field.type);
    // Etykieta w ramce pola jest jednowierszowa i długą ucina wielokropkiem
    // („Na stacji metra / na szlaku pomiędzy stacjami m…"). Długie etykiety
    // idą więc nad pole, w całości — wydający ma wiedzieć, co wpisuje.
    final labelAbove = field.label.length > 22;
    final textField = _input(input, labelInside: !labelAbove);
    if (!labelAbove) return textField;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(field.label, style: const TextStyle(fontSize: 16)),
        const SizedBox(height: 6),
        textField,
      ],
    );
  }

  Widget _input(OrderFieldInput input, {required bool labelInside}) {
    return TextFormField(
      initialValue: value,
      enabled: enabled,
      onChanged: onChanged,
      keyboardType: input.keyboard,
      textCapitalization: input.capitalization,
      inputFormatters: input.formatters,
      minLines: 1,
      maxLines: input.multiline ? null : 1,
      style: const TextStyle(fontSize: 18),
      decoration: InputDecoration(
        labelText: labelInside ? field.label : null,
        hintText: field.hint.isEmpty ? null : field.hint,
        border: const OutlineInputBorder(),
        errorText: !showMissing ? null : (value.trim().isEmpty ? 'Uzupełnij' : formatError),
        errorMaxLines: 2,
      ),
    );
  }
}
